using System;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using HarmonyLib;
using OpenTK.Graphics.OpenGL;
using OpenTK.Mathematics;
using Vintagestory.API.Client;
using Vintagestory.API.Config;
using Vintagestory.Client.NoObf;

namespace MacDisplay.Temporal
{
    // Per-object history.. The logic without GL is in HistoryLogic.cs.
    //
    // Gives every draw of a Dynamic-family program (ShaderInject.FamilyOf) the per-draw uniforms of the injected GLSL:
    //   mefx_prevViewProj     the previous view-projection of the SAME kind as the projection the draw uses: ShaderInject
    //                         uploads the main one on every Use(); this replaces it with the first-person hand's when
    //                         the game uploads the hand projection as "projectionMatrix";
    //   mefx_prevModelMatrix  last frame's "modelMatrix" of the same object, found by identity history, with
    //   mefx_hasPrevModel     1 when it is valid (0 = the shader uses camera-only motion);
    //   MefxAnimationPrev     last frame's bone matrices of the same animator, in one companion uniform buffer at
    //   mefx_hasPrevBones     binding point Mefx.PrevBonesBinding, with 1 when they are last frame's.
    //
    // Patch points (game 1.22.7):
    //   ShaderProgramBase.UniformMatrix(string, float[])  (329586) prefix, never skips the game's upload;
    //   ShaderProgramBase.UniformMatrix(string, Matrix4&) (329598) prefix: the sun and the moon upload their
    //       "modelMatrix" to the standard program through this overload (SystemRenderSunMoon);
    //   UBO.Update(object, int, int)                      (328995) prefix at Priority.First: Mac Essentials'
    //       Uploads.UboUpdatePrefix patches the same method and skips the original, and Harmony (2.4.2) runs no
    //       further prefix after one has returned false, so this one must come first (checked);
    //   ShaderProgramBase.Use()                           (329731) postfix: clears the program's "has previous" flags.
    //       They belong to one draw; a later use that sets its matrices some way these hooks don't see (raw GL, an
    //       overload added later) must get camera-only motion, not another object's previous matrix;
    //   ClientPlatformWindows.CreateShaderProgram         (326906) postfix: program ids are reused across relinks, so
    //       the per-program table is dropped whenever a program is (re)created.
    // Every hook returns at once while Temporal.Active is false.
    public static class History
    {
        /// <summary>When true (default), bones that are new or bit-identical to last frame's are not uploaded to the
        /// companion buffer at all and mefx_hasPrevBones is 0: the injected vertex shader then reads the CURRENT
        /// bones (ShaderInjectTemplates: "if (mefx_hasPrevBones == 1) ... MefxPrevBones ... else ... ElementTransforms";
        /// ShaderInject's mvtest checks that with garbage in the previous buffer). Saves the whole upload for animators in
        /// their default pose or standing still; costs a compare that stops at the first changed joint for the rest.
        /// False: every upload is mirrored (the current bones stand in as "previous" on first sight).</summary>
        internal static bool SkipUnchangedBones = true;

        /// <summary>How previous bones reach the GPU: true = streamed into one large buffer (default), false = a
        /// block-sized buffer replaced on every upload. See Upload(). Takes effect at the next frame.</summary>
        internal static bool StreamBones = true;
        /// <summary>Size of the streaming buffer: about 340 uploads of a 45-joint animal before it is replaced mid-frame.</summary>
        const int StreamBytes = 1 << 20;

        // ------------------------------------------------------------ per-program state
        sealed class Prog
        {
            public bool Dynamic;              // has at least one of the per-draw uniforms
            public bool HasBones;             // has the MefxAnimationPrev block
            public int LocPrevViewProj = -1, LocPrevModel = -1, LocHasPrevModel = -1, LocHasPrevBones = -1;
            public UBORef AnimUbo;            // the program's own "Animation" buffer (resolved on first use)
            public bool ModelFlag, BonesFlag; // what mefx_hasPrevModel / mefx_hasPrevBones hold in the program now
            public bool VpHand;               // mefx_prevViewProj holds the hand's (set since the last Use())
            public float[] Matrix4Key;        // identity (and float copy) for "modelMatrix" uploads that come as a Matrix4
        }

        static readonly Prog NotMine = new Prog();
        static Prog[] progs = new Prog[512]; // by GL program id
        const int MaxProgramId = 1 << 16;

        static readonly ModelHistory models = new ModelHistory();
        static readonly BoneHistory bones = new BoneHistory();

        static bool broken;
        static IRenderAPI render;

        // the companion buffer for MefxAnimationPrev
        static int prevBonesUbo, prevBonesSize; // prevBonesSize = bytes one draw's block needs (the largest block seen)
        static float[] scratch = new float[0];  // one block, for the whole-buffer path and for partial updates
        // streaming path: one large buffer, each upload written behind the last one and bound as a range
        static int streamCapacity, streamCursor, streamBound, streamAlign; // streamBound = offset of the range bound now
        static bool streaming;                  // how the buffer was last created

        // counters of the frame in progress, and the last finished frame (for .mefx stats)
        struct Counters
        {
            public int ModelHit, ModelMiss, ModelJump, ModelShift, ModelEntries;
            public int BoneHit, BoneMiss, BoneSame, BoneEntries, BoneUploads, BoneSkipped, BoneOther;
            public long BoneBytes, BoneBufferBytes;
            public int ProjMain, ProjHand, ProjHandNoPrev, ProjOther, ViewOther;
        }
        static Counters cur, last;

        // ------------------------------------------------------------ patches
        internal static void Patch(Harmony h)
        {
            PatchOne(h, "UniformMatrix", AccessTools.Method(typeof(ShaderProgramBase), "UniformMatrix", new[] { typeof(string), typeof(float[]) }),
                prefix: new HarmonyMethod(typeof(History), nameof(UniformMatrixPrefix)));
            PatchOne(h, "UniformMatrix(Matrix4)", AccessTools.Method(typeof(ShaderProgramBase), "UniformMatrix", new[] { typeof(string), typeof(Matrix4).MakeByRefType() }),
                prefix: new HarmonyMethod(typeof(History), nameof(UniformMatrix4Prefix)));
            PatchOne(h, "UBO.Update", AccessTools.Method(typeof(UBO), "Update", new[] { typeof(object), typeof(int), typeof(int) }),
                prefix: new HarmonyMethod(typeof(History), nameof(UboUpdatePrefix)) { priority = Priority.First });
            PatchOne(h, "Use", AccessTools.Method(typeof(ShaderProgramBase), "Use"),
                postfix: new HarmonyMethod(typeof(History), nameof(UsePostfix)));
            PatchOne(h, "CreateShaderProgram", AccessTools.Method(typeof(ClientPlatformWindows), "CreateShaderProgram"),
                postfix: new HarmonyMethod(typeof(History), nameof(ProgramCreatedPostfix)));
        }

        static void PatchOne(Harmony h, string what, System.Reflection.MethodBase m, HarmonyMethod prefix = null, HarmonyMethod postfix = null)
        {
            if (m == null) { Core.Log($"Temporal history: {what} not found, moving objects keep camera-only motion"); return; }
            try { h.Patch(m, prefix: prefix, postfix: postfix); }
            catch (Exception e) { Core.Log($"Temporal history: patching {what} failed: {e.Message}"); }
        }

        /// <summary>The game methods this package patches. They are small enough for the JIT to inline into callers
        /// that are already compiled when the feature is switched on in a running game;</summary>
        public static System.Reflection.MethodBase[] PatchTargets() => new System.Reflection.MethodBase[]
        {
            AccessTools.Method(typeof(ShaderProgramBase), "UniformMatrix", new[] { typeof(string), typeof(float[]) }),
            AccessTools.Method(typeof(ShaderProgramBase), "UniformMatrix", new[] { typeof(string), typeof(Matrix4).MakeByRefType() }),
            AccessTools.Method(typeof(UBO), "Update", new[] { typeof(object), typeof(int), typeof(int) }),
            AccessTools.Method(typeof(ShaderProgramBase), "Use"),
        };

        /// <summary>
        /// Stops the JIT inlining both ShaderProgramBase.UniformMatrix overloads into their callers, without patching
        /// them. Meant to be called once at game start (from Temporal.Apply), whatever the setting says: they are
        /// 27 and 20 bytes of IL, and a caller that was optimised with it inlined before the feature is switched on never
        /// reaches a prefix added later (measured: 0 of 1000 calls). Changes no
        /// behaviour; costs one call per matrix upload instead of none.
        /// </summary>
        public static void PrepareEarly() => DisableInlining(PatchTargets());

        /// <summary>MonoMod's own switch, the one Harmony flips when it patches a method (sets the method's
        /// "not inlinable" flag in the runtime). Only affects callers compiled afterwards. Any package with a late
        /// patch on a small method can use it.</summary>
        public static void DisableInlining(params System.Reflection.MethodBase[] methods)
        {
            try
            {
                Type triple = Type.GetType("MonoMod.Core.Platforms.PlatformTriple, MonoMod.Core", false);
                Type iruntime = Type.GetType("MonoMod.Core.Platforms.IRuntime, MonoMod.Core", false);
                if (triple == null || iruntime == null) { Core.Log("Temporal: MonoMod.Core not found, switching on in a running game may miss some draws until restart"); return; }
                object current = triple.GetProperty("Current").GetValue(null);
                object runtime = triple.GetProperty("Runtime").GetValue(current);
                var disable = iruntime.GetMethod("DisableInlining");
                foreach (var m in methods) if (m != null) disable.Invoke(runtime, new object[] { m });
            }
            catch (Exception e) { Core.Log("Temporal: could not prepare methods for late patching: " + e.Message); }
        }

        // ------------------------------------------------------------ frame lifecycle
        /// <summary>Called once per world frame (Temporal's MainRenderLoop prefix): advance the history generation.</summary>
        public static void BeginFrame()
        {
            if (!Temporal.Active) return;
            cur.ModelHit = models.Hits; cur.ModelMiss = models.Misses; cur.ModelJump = models.Jumps; cur.ModelShift = models.Shifted;
            cur.ModelEntries = models.Entries;
            cur.BoneHit = bones.Hits; cur.BoneMiss = bones.Misses; cur.BoneSame = bones.Unchanged; cur.BoneEntries = bones.Entries;
            last = cur;
            cur = default;

            models.BeginFrame();
            bones.BeginFrame();
            render = World.Api?.Render;
            if (broken) return;
            try
            {
                // every injected entityanimated program reads the block at binding 1, also for draws that never
                // pass through UBO.Update, so the buffer must always be there and big enough
                if (prevBonesUbo == 0 || streaming != StreamBones) EnsureCompanion(0);
                else
                {
                    if (streaming) GL.BindBufferRange(BufferRangeTarget.UniformBuffer, Mefx.PrevBonesBinding, prevBonesUbo, (IntPtr)streamBound, prevBonesSize);
                    else GL.BindBufferBase(BufferRangeTarget.UniformBuffer, Mefx.PrevBonesBinding, prevBonesUbo);
                    GL.BindBuffer(BufferTarget.UniformBuffer, 0);
                }
            }
            catch (Exception e) { Fail(e); }
        }

        /// <summary>Drops all per-object history (the upscaler consumed a reset). The next frame starts from misses.</summary>
        public static void Reset()
        {
            models.Clear();
            bones.Clear();
        }

        /// <summary>Frees the GL buffer and the histories (the feature was switched off).</summary>
        public static void Dispose()
        {
            if (prevBonesUbo != 0)
            {
                try { GL.DeleteBuffer(prevBonesUbo); } catch { }
                prevBonesUbo = 0;
                prevBonesSize = 0;
            }
            Reset();
            broken = false;
        }

        public static string Stats()
        {
            var c = last;
            int m = c.ModelHit + c.ModelMiss, b = c.BoneHit + c.BoneMiss;
            return $"History{(broken ? " (stopped after an error, see the log)" : "")}: " +
                   $"model matrices {c.ModelHit}/{m} with history ({c.ModelJump} jumped, {c.ModelShift} re-matched, {c.ModelEntries} arrays); " +
                   $"bones {c.BoneHit}/{b} with history ({c.BoneEntries} animators, {c.BoneUploads} uploads {c.BoneBytes / 1024.0:0.#} KB data, " +
                   $"{c.BoneBufferBytes / 1024.0:0.#} KB buffers{(SkipUnchangedBones ? $", {c.BoneSkipped} skipped" : "")}{(c.BoneOther > 0 ? $", {c.BoneOther} untracked" : "")}); " +
                   $"projection main {c.ProjMain}, hand {c.ProjHand}{(c.ProjHandNoPrev > 0 ? $" ({c.ProjHandNoPrev} without previous)" : "")}, other {c.ProjOther}; " +
                   $"view not the camera's {c.ViewOther}";
        }

        // ------------------------------------------------------------ program table
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        static Prog Lookup(ShaderProgramBase p)
        {
            int id = p.ProgramId;
            var t = progs;
            if ((uint)id < (uint)t.Length)
            {
                var st = t[id];
                if (st != null) return st;
            }
            return Resolve(id);
        }

        /// <summary>First use of a program since it was linked. The program is the one in use (every caller checks),
        /// so its flags can be put into a known state here.</summary>
        static Prog Resolve(int id)
        {
            if (id <= 0 || id >= MaxProgramId) return NotMine;
            if (id >= progs.Length) Array.Resize(ref progs, Math.Max(progs.Length * 2, id + 1));
            Prog st = NotMine;
            var fam = ShaderInject.FamilyOf(id);
            if (fam == Family.Dynamic || fam == Family.DynamicInstanced)
            {
                var n = new Prog
                {
                    LocPrevViewProj = GL.GetUniformLocation(id, Mefx.UPrevViewProj),
                    LocPrevModel = GL.GetUniformLocation(id, Mefx.UPrevModel),
                    LocHasPrevModel = GL.GetUniformLocation(id, Mefx.UHasPrevModel),
                    LocHasPrevBones = GL.GetUniformLocation(id, Mefx.UHasPrevBones),
                };
                if (n.LocPrevModel < 0 || n.LocHasPrevModel < 0) n.LocPrevModel = n.LocHasPrevModel = -1; // only as a pair
                int block = GL.GetUniformBlockIndex(id, Mefx.PrevBonesBlock);
                if (block >= 0)
                {
                    // ShaderInject.AfterLink sets this binding; setting it again is harmless, and without it the block
                    // would silently read binding 0, the current bones
                    GL.GetActiveUniformBlock(id, block, ActiveUniformBlockParameter.UniformBlockBinding, out int binding);
                    if (binding != Mefx.PrevBonesBinding) GL.UniformBlockBinding(id, block, Mefx.PrevBonesBinding);
                    GL.GetActiveUniformBlock(id, block, ActiveUniformBlockParameter.UniformBlockDataSize, out int blockSize);
                    EnsureCompanion(blockSize);
                    n.HasBones = true;
                }
                n.Dynamic = n.LocPrevViewProj >= 0 || n.LocHasPrevModel >= 0 || n.HasBones;
                if (n.Dynamic)
                {
                    if (n.LocHasPrevModel >= 0) GL.Uniform1(n.LocHasPrevModel, 0);
                    if (n.LocHasPrevBones >= 0) GL.Uniform1(n.LocHasPrevBones, 0);
                    st = n;
                }
            }
            progs[id] = st;
            return st;
        }

        static void ProgramCreatedPostfix()
        {
            Array.Clear(progs, 0, progs.Length);
            if (!Temporal.Active) Dispose(); // switched off: this reload removes the injection, nothing reads the buffer
        }

        // ------------------------------------------------------------ render stage
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        static int Stage()
        {
            var r = render;
            return r != null ? (int)r.CurrentRenderStage : -1;
        }

        /// <summary>Stages whose draws land in Primary (and so in the motion target): Before 0, Opaque 1, OIT 2,
        /// AfterOIT 3, AfterPostProcessing 8, AfterFinalComposition 11. The shadow stages (4-7) use other programs;
        /// AfterBlit 9, Ortho 10 and Done 12 draw into the window after the upscale, where the motion output goes
        /// nowhere, so GUI item and entity draws cost nothing here. Unknown (-1) counts as world.</summary>
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        static bool WorldStage(int s) => s <= 3 || s == 8 || s == 11;

        // ------------------------------------------------------------ ShaderProgramBase.UniformMatrix(string, float[])
        static void UniformMatrixPrefix(ShaderProgramBase __instance, string __0, float[] __1)
        {
            if (!Temporal.Active || broken || CostSwitch.NoHistory) return;
            if (__0 == null || __1 == null) return;
            int len = __0.Length; // "modelMatrix" 11, "projectionMatrix" 16, "viewMatrix" 10
            if (len != 11 && len != 16 && len != 10) return;
            try
            {
                // the game throws right after this prefix when the program isn't the one in use
                if (!ReferenceEquals(ShaderProgramBase.CurrentShaderProgram, __instance)) return;
                var st = Lookup(__instance);
                if (!st.Dynamic) return;
                if (len == 11) { if (__0 == "modelMatrix") OnModel(st, __1); }
                else if (len == 16) { if (__0 == "projectionMatrix") OnProjection(st, __1); }
                else if (__0 == "viewMatrix") OnView(__1);
            }
            catch (Exception e) { Fail(e); }
        }

        // ------------------------------------------------------------ ShaderProgramBase.UniformMatrix(string, Matrix4&)
        static unsafe void UniformMatrix4Prefix(ShaderProgramBase __instance, string __0, ref Matrix4 __1)
        {
            if (!Temporal.Active || broken || CostSwitch.NoHistory) return;
            if (__0 == null) return;
            int len = __0.Length;
            if (len != 11 && len != 16 && len != 10) return;
            try
            {
                if (!ReferenceEquals(ShaderProgramBase.CurrentShaderProgram, __instance)) return;
                var st = Lookup(__instance);
                if (!st.Dynamic) return;
                // GL.UniformMatrix4(location, false, ref Matrix4) sends the struct's 16 floats in memory order, so that
                // order is the column-major float[16] the other overload takes (the translation is floats 12..14).
                if (len == 11)
                {
                    if (__0 != "modelMatrix") return;
                    // No array to recognise the object by: the program's own key stands in, and the k-th such upload
                    // in a frame is slot k (sun, then moon), with the same neighbour and jump guards as shared arrays.
                    var key = st.Matrix4Key ??= new float[16];
                    fixed (Matrix4* p = &__1) new ReadOnlySpan<float>(p, 16).CopyTo(key);
                    OnModel(st, key);
                    return;
                }
                fixed (Matrix4* p = &__1) new ReadOnlySpan<float>(p, 16).CopyTo(matrix4Copy);
                if (len == 16) { if (__0 == "projectionMatrix") OnProjection(st, matrix4Copy); }
                else if (__0 == "viewMatrix") OnView(matrix4Copy);
            }
            catch (Exception e) { Fail(e); }
        }
        static readonly float[] matrix4Copy = new float[16];

        static unsafe void OnModel(Prog st, float[] m)
        {
            if (st.LocHasPrevModel < 0 || m.Length < 16) return;
            int stage = Stage();
            if (!WorldStage(stage)) return;
            var cd = FrameState.CamDelta;
            if (models.Record(m, stage, cd[0], cd[1], cd[2], out float[] prev, out int at))
            {
                fixed (float* p = &prev[at]) GL.UniformMatrix4(st.LocPrevModel, 1, false, p);
                if (!st.ModelFlag) { GL.Uniform1(st.LocHasPrevModel, 1); st.ModelFlag = true; }
            }
            else if (st.ModelFlag) { GL.Uniform1(st.LocHasPrevModel, 0); st.ModelFlag = false; }
        }

        static void OnProjection(Prog st, float[] m)
        {
            if (st.LocPrevViewProj < 0) return;
            if (!WorldStage(Stage())) return;
            // ShaderInject's Use() postfix puts the MAIN previous view-projection into the program on every Use(), or a
            // zero matrix while there is no previous camera (the shader then writes "derive from depth"). So only a
            // draw with the hand projection needs another one, and a draw after it in the same Use() the main one back.
            bool valid = FrameState.HistoryValid && FrameState.RenderW > 0 && FrameState.RenderH > 0; // ShaderInject's rule
            var kind = HistoryMath.Classify(m, FrameState.ProjMainJit, FrameState.ProjHandJit, FrameState.HandValid);
            if (kind == ProjKind.Hand)
            {
                cur.ProjHand++;
                if (!valid) return;
                float[] vp = FrameState.PrevViewProjHand;
                if (!FrameState.HandPrevValid)
                {
                    // no hand projection last frame (just entered first person): this frame's hand projection with
                    // last frame's view. The hand's field of view is a setting; it doesn't change between frames.
                    cur.ProjHandNoPrev++;
                    HistoryMath.Mul(FrameState.ProjHandUnjit, FrameState.ViewPrev, handVp);
                    vp = handVp;
                }
                GL.UniformMatrix4(st.LocPrevViewProj, 1, false, vp);
                st.VpHand = true;
                return;
            }
            if (kind == ProjKind.Main) cur.ProjMain++; else cur.ProjOther++; // other: not issued by Jitter this frame; main is the best guess
            if (st.VpHand)
            {
                GL.UniformMatrix4(st.LocPrevViewProj, 1, false, valid ? FrameState.PrevViewProjMain : Zero16);
                st.VpHand = false;
            }
        }
        static readonly float[] handVp = new float[16], Zero16 = new float[16];

        static void OnView(float[] m)
        {
            // every Dynamic draw in the game and the 37 mods uses the camera's origin view (CameraMatrixOriginf, or the
            // modelview stack loaded with it). The previous view-projection assumes that; this only counts exceptions.
            if (!WorldStage(Stage())) return;
            if (!HistoryMath.Same16(m, FrameState.ViewCur)) cur.ViewOther++;
        }

        // ------------------------------------------------------------ UBO.Update(object, int, int)
        static unsafe void UboUpdatePrefix(UBO __instance, object data, int offset, int size)
        {
            if (!Temporal.Active || broken || CostSwitch.NoHistory) return;
            try
            {
                var p = ShaderProgramBase.CurrentShaderProgram;
                if (p == null || data == null) return;
                var st = Lookup(p);
                if (!st.HasBones) return;
                if (!ReferenceEquals(st.AnimUbo, __instance))
                {
                    // resolved late: the game creates the buffer after linking (initUbos)
                    if (p.UBOs == null || !p.UBOs.TryGetValue("Animation", out st.AnimUbo) || !ReferenceEquals(st.AnimUbo, __instance)) return;
                }
                if (!WorldStage(Stage())) return;
                if (__instance.Size > prevBonesSize) EnsureCompanion(__instance.Size);
                if (size <= 0 || offset < 0 || offset + size > prevBonesSize) return; // not a valid update: the game's business

                bool hit = false;
                if (data is float[] arr && offset == 0 && (size & 3) == 0 && (size >> 2) <= arr.Length)
                {
                    int floats = size >> 2;
                    hit = bones.Record(arr, floats, SkipUnchangedBones, out float[] prev, out bool changed);
                    if (SkipUnchangedBones && (!hit || !changed))
                    {
                        cur.BoneSkipped++;
                        SetBonesFlag(st, false);
                        return;
                    }
                    fixed (float* src = hit ? prev : arr) cur.BoneBufferBytes += Upload(src, size);
                }
                else
                {
                    // not the animator's float[] (or a partial update): no history, the block mirrors the current upload
                    cur.BoneOther++;
                    GCHandle h;
                    try { h = GCHandle.Alloc(data, GCHandleType.Pinned); }
                    catch (ArgumentException) { SetBonesFlag(st, false); return; }
                    try
                    {
                        // the rest of the block keeps what the scratch copy last held
                        fixed (float* s = scratch)
                        {
                            System.Buffer.MemoryCopy((void*)h.AddrOfPinnedObject(), (byte*)s + offset, prevBonesSize - offset, size);
                            cur.BoneBufferBytes += Upload(s, prevBonesSize);
                        }
                    }
                    finally { h.Free(); }
                }
                cur.BoneUploads++;
                cur.BoneBytes += size;
                SetBonesFlag(st, hit);
            }
            catch (Exception e) { Fail(e); }
        }

        static void SetBonesFlag(Prog st, bool on)
        {
            if (st.LocHasPrevBones < 0) return;
            if (st.BonesFlag != on) { GL.Uniform1(st.LocHasPrevBones, on ? 1 : 0); st.BonesFlag = on; }
        }

        /// <summary>Puts <paramref name="bytes"/> bytes at the start of the block the next draw reads at binding
        /// Mefx.PrevBonesBinding. Returns the bytes handed to GL.
        ///
        /// Streaming (StreamBones, the default): the bytes are written behind the previous upload in one large buffer
        /// through an unsynchronised map, and that position is bound as the block's range. Earlier draws read earlier
        /// positions and a position is never written twice: when the buffer is full it is replaced by new memory
        /// (the old memory stays with the draws that use it). The unsynchronised map is what Uploads uses for the
        /// chunk pools. Only the bones are copied. Measured: +0.3 to 0.6 us per upload.
        ///
        /// Whole buffer: a block-sized buffer replaced with glBufferData on every upload, exactly what Uploads does
        /// for the game's own uniform buffers (glBufferSubData on a buffer that earlier draws still use is what makes
        /// Apple's driver cut its command buffer). Copies the whole block (14,720 bytes at the default 230 joints).
        /// Measured: +0.9 to 1.6 us per upload. Also the fallback if the streamed map ever fails.</summary>
        static unsafe int Upload(float* src, int bytes)
        {
            if (streaming)
            {
                if (streamCursor + prevBonesSize > streamCapacity) StreamRestart();
                GL.BindBufferRange(BufferRangeTarget.UniformBuffer, Mefx.PrevBonesBinding, prevBonesUbo, (IntPtr)streamCursor, prevBonesSize);
                IntPtr dst = GL.MapBufferRange(BufferTarget.UniformBuffer, (IntPtr)streamCursor, bytes,
                    MapBufferAccessMask.MapWriteBit | MapBufferAccessMask.MapInvalidateRangeBit | MapBufferAccessMask.MapUnsynchronizedBit);
                if (dst != IntPtr.Zero)
                {
                    System.Buffer.MemoryCopy(src, (void*)dst, bytes, bytes);
                    GL.UnmapBuffer(BufferTarget.UniformBuffer);
                    GL.BindBuffer(BufferTarget.UniformBuffer, 0);
                    streamBound = streamCursor;
                    streamCursor += (bytes + streamAlign - 1) / streamAlign * streamAlign;
                    return bytes;
                }
                while (GL.GetError() != ErrorCode.NoError) { }
                Core.Log("Temporal history: the streamed bone buffer could not be mapped, using a whole buffer per upload instead");
                StreamBones = false;
                EnsureCompanion(0); // recreates it block-sized
            }
            fixed (float* s = scratch)
            {
                if (src != s) System.Buffer.MemoryCopy(src, s, prevBonesSize, bytes);
                GL.BindBufferBase(BufferRangeTarget.UniformBuffer, Mefx.PrevBonesBinding, prevBonesUbo);
                GL.BufferData(BufferTarget.UniformBuffer, prevBonesSize, (IntPtr)s, BufferUsageHint.DynamicDraw);
                GL.BindBuffer(BufferTarget.UniformBuffer, 0);
            }
            return prevBonesSize;
        }

        /// <summary>New memory for the streaming buffer (the old one stays with the draws that use it), writing from
        /// the start again. The block stays bound, so a draw that uploads nothing still has a buffer behind it.</summary>
        static void StreamRestart()
        {
            GL.BindBufferRange(BufferRangeTarget.UniformBuffer, Mefx.PrevBonesBinding, prevBonesUbo, IntPtr.Zero, prevBonesSize);
            GL.BufferData(BufferTarget.UniformBuffer, streamCapacity, IntPtr.Zero, BufferUsageHint.StreamDraw);
            GL.BindBuffer(BufferTarget.UniformBuffer, 0);
            streamCursor = streamBound = 0;
        }

        /// <summary>Creates or grows the companion buffer and binds it at Mefx.PrevBonesBinding. The game only ever
        /// uses uniform binding point 0 (UBO.Bind), so point 1 stays ours.</summary>
        static void EnsureCompanion(int minBytes)
        {
            int want = Math.Max(Math.Max(minBytes, prevBonesSize), GlobalConstants.MaxAnimatedElements * 64);
            want = (want + 15) & ~15;
            if (prevBonesUbo != 0 && want <= prevBonesSize && streaming == StreamBones) return;
            if (prevBonesUbo == 0) prevBonesUbo = GL.GenBuffer();
            if (scratch.Length * 4 < want) Array.Resize(ref scratch, want / 4);
            prevBonesSize = want;
            streaming = StreamBones;
            if (streaming)
            {
                GL.GetInteger(GetPName.UniformBufferOffsetAlignment, out streamAlign);
                if (streamAlign < 16) streamAlign = 16;
                streamCapacity = Math.Max(StreamBytes, want * 4);
                GL.BindBuffer(BufferTarget.UniformBuffer, prevBonesUbo);
                GL.BufferData(BufferTarget.UniformBuffer, streamCapacity, IntPtr.Zero, BufferUsageHint.StreamDraw);
                StreamRestart();
                return;
            }
            GL.BindBufferBase(BufferRangeTarget.UniformBuffer, Mefx.PrevBonesBinding, prevBonesUbo);
            GL.BufferData(BufferTarget.UniformBuffer, want, scratch, BufferUsageHint.DynamicDraw);
            GL.BindBuffer(BufferTarget.UniformBuffer, 0);
        }

        // ------------------------------------------------------------ ShaderProgramBase.Use()
        static void UsePostfix(ShaderProgramBase __instance)
        {
            if (!Temporal.Active || CostSwitch.NoHistory) return;
            try
            {
                var st = Lookup(__instance);
                if (!st.Dynamic) return;
                st.VpHand = false; // ShaderInject's postfix on this same Use() uploads the main one again
                // The flags belong to the draw they were set for. Every draw these hooks see sets them again after
                // this; one they don't see gets camera-only motion instead of another object's previous matrix.
                if (st.ModelFlag) { GL.Uniform1(st.LocHasPrevModel, 0); st.ModelFlag = false; }
                if (st.BonesFlag) { GL.Uniform1(st.LocHasPrevBones, 0); st.BonesFlag = false; }
            }
            catch (Exception e) { Fail(e); }
        }

        static void Fail(Exception e)
        {
            if (broken) return;
            broken = true;
            Core.Log("Temporal history stopped (moving objects fall back to camera-only motion): " + e);
        }
    }
}
