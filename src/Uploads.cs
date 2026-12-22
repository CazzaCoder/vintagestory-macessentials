using System;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using HarmonyLib;
using OpenTK.Graphics.OpenGL;
using Vintagestory.API.Client;
using Vintagestory.Client.NoObf;

namespace MacDisplay
{
    /// <summary>
    /// Faster GPU buffer updates on Apple's OpenGL. Updating a buffer with glBufferSubData while earlier GL work
    /// still refers to it makes Apple's driver cut the current command buffer and submit it to the kernel on the
    /// spot. Two places in the game hit that many times a frame:
    ///  - chunk meshes: while terrain streams in, dozens of new chunk parts a frame go into the same big pooled
    ///    buffers, one glBufferSubData each (measured: up to half of every frame while travelling);
    ///  - animated entities: each one rewrites the same uniform buffer (its bone matrices) right before drawing.
    /// Chunk uploads instead write straight into the buffer with an unsynchronised map. That is what the game
    /// already does on Windows and Linux (persistently mapped buffers, which macOS's OpenGL 4.1 lacks), and it
    /// is safe for the same reason: the chunk pools keep a freed slot hidden for 3 frames before reusing it
    /// (MeshDataPoolMasterManager.DelayedPoolLocationRemoval), so nothing the GPU may still draw is overwritten.
    /// Uniform buffers are replaced whole ("orphaned"), which the driver handles by switching to new memory.
    /// Measured on an M4 Pro (half-res, standing near animals): 80 -> 116 fps; uploads while travelling 0.8 -> 0.1 ms/frame.
    /// </summary>
    public static class Uploads
    {
        // pooled meshes whose slots are reused only after the delayed removal (the chunk pools); the only meshes the
        // unsynchronised path is used for
        static readonly ConditionalWeakTable<MeshRef, object> poolMeshes = new();
        // last contents of each uniform buffer, so a partial update can replace the buffer whole
        static readonly ConditionalWeakTable<UBO, byte[]> uboShadows = new();

        public static void Apply(Harmony h)
        {
            var alloc = AccessTools.Method(typeof(MeshDataPoolMasterManager), "AddModelDataPool");
            var update = AccessTools.Method(typeof(ClientPlatformWindows), "UpdateMesh");
            if (alloc != null && update != null)
            {
                h.Patch(alloc, postfix: new HarmonyMethod(typeof(Uploads), nameof(PoolAllocated)));
                h.Patch(update, prefix: new HarmonyMethod(typeof(Uploads), nameof(UpdateMeshPrefix)));
            }
            else Core.Log("Chunk upload speed-up: game methods not found, skipped");

            var ubo = AccessTools.Method(typeof(UBO), "Update", new[] { typeof(object), typeof(int), typeof(int) });
            if (ubo != null) h.Patch(ubo, prefix: new HarmonyMethod(typeof(Uploads), nameof(UboUpdatePrefix)));
            else Core.Log("Uniform upload speed-up: UBO.Update not found, skipped");
        }

        static readonly AccessTools.FieldRef<MeshDataPool, MeshRef> PoolRef = AccessTools.FieldRefAccess<MeshDataPool, MeshRef>("modelRef");

        static void PoolAllocated(MeshDataPoolMasterManager __instance, MeshDataPool pool)
        {
            try
            {
                if (!__instance.DelayedPoolLocationRemoval) return; // freed slots would be reused at once: not safe
                var r = PoolRef(pool);
                if (r != null) poolMeshes.AddOrUpdate(r, null);
            }
            catch { }
        }

        // ------------------------------------------------------------------ chunk pools
        static bool UpdateMeshPrefix(MeshRef modelRef, MeshData data)
        {
            if (!Fixes.ChunkUploads || modelRef is not VAO vao || vao.Persistent || !poolMeshes.TryGetValue(modelRef, out _)) return true;
            try
            {
                if (data.xyz != null) Put(vao.xyzVboId, data.XyzOffset, data.xyz, data.XyzCount);
                if (data.Normals != null && data.VerticesCount > 0) Put(vao.normalsVboId, data.NormalsOffset, data.Normals, data.VerticesCount);
                if (data.Uv != null && data.UvCount > 0) Put(vao.uvVboId, data.UvOffset, data.Uv, data.UvCount);
                if (data.Rgba != null && data.RgbaCount > 0) Put(vao.rgbaVboId, data.RgbaOffset, data.Rgba, data.RgbaCount);
                if (data.Flags != null && data.FlagsCount > 0) Put(vao.flagsVboId, data.FlagsOffset, data.Flags, data.FlagsCount);
                if (data.CustomFloats != null && data.CustomFloats.Count > 0) Put(vao.customDataFloatVboId, data.CustomFloats.BaseOffset, data.CustomFloats.Values, data.CustomFloats.Count);
                if (data.CustomShorts != null && data.CustomShorts.Count > 0) Put(vao.customDataShortVboId, data.CustomShorts.BaseOffset, data.CustomShorts.Values, data.CustomShorts.Count);
                if (data.CustomInts != null && data.CustomInts.Count > 0) Put(vao.customDataIntVboId, data.CustomInts.BaseOffset, data.CustomInts.Values, data.CustomInts.Count);
                if (data.CustomBytes != null && data.CustomBytes.Count > 0) Put(vao.customDataByteVboId, data.CustomBytes.BaseOffset, data.CustomBytes.Values, data.CustomBytes.Count);
                if (data.Indices != null)
                {
                    Put(vao.vboIdIndex, data.IndicesOffset, data.Indices, data.IndicesCount);
                    vao.IndicesCount = data.IndicesCount;
                }
                return false;
            }
            catch (Exception e)
            {
                Core.Log("Chunk upload speed-up failed, back to the game's own uploads: " + e.Message);
                Fixes.MarkBroken("chunkup", e.Message); // this session only; the saved choice is kept
                return true;
            }
        }

        static unsafe void Put<T>(int buffer, int offsetBytes, T[] src, int count) where T : unmanaged
        {
            int bytes = count * sizeof(T);
            if (buffer == 0 || bytes <= 0) return;
            fixed (T* p = src)
            {
                GL.BindBuffer(BufferTarget.CopyWriteBuffer, buffer);
                var dst = GL.MapBufferRange(BufferTarget.CopyWriteBuffer, (IntPtr)offsetBytes, bytes,
                    BufferAccessMask.MapWriteBit | BufferAccessMask.MapInvalidateRangeBit | BufferAccessMask.MapUnsynchronizedBit);
                if (dst == IntPtr.Zero) { GL.BindBuffer(BufferTarget.CopyWriteBuffer, 0); throw new InvalidOperationException("glMapBufferRange returned null"); }
                System.Buffer.MemoryCopy(p, (void*)dst, bytes, bytes);
                GL.UnmapBuffer(BufferTarget.CopyWriteBuffer);
                GL.BindBuffer(BufferTarget.CopyWriteBuffer, 0);
            }
        }

        // ------------------------------------------------------------------ uniform buffers
        static bool UboUpdatePrefix(UBO __instance, object data, int offset, int size)
        {
            if (!Fixes.UniformUploads) return true;
            try
            {
                int total = __instance.Size;
                if (offset < 0 || size <= 0 || offset + size > total) return true;
                if (!uboShadows.TryGetValue(__instance, out var shadow))
                {
                    shadow = new byte[total];
                    // one-time read of what's there now, so bytes outside later partial updates are kept
                    GL.BindBuffer(BufferTarget.UniformBuffer, __instance.Handle);
                    GL.GetBufferSubData(BufferTarget.UniformBuffer, IntPtr.Zero, total, shadow);
                    uboShadows.AddOrUpdate(__instance, shadow);
                }
                var h = GCHandle.Alloc(data, GCHandleType.Pinned);
                try { Marshal.Copy(h.AddrOfPinnedObject(), shadow, offset, size); }
                finally { h.Free(); }
                __instance.Bind();
                GL.BufferData(BufferTarget.UniformBuffer, total, shadow, BufferUsageHint.DynamicDraw);
                __instance.Unbind();
                return false;
            }
            catch (Exception e)
            {
                Core.Log("Uniform upload speed-up failed, back to the game's own uploads: " + e.Message);
                Fixes.MarkBroken("uboup", e.Message); // this session only; the saved choice is kept
                return true;
            }
        }
    }
}
