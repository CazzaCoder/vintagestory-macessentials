using System;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;

namespace MacDisplay.Temporal
{
    // The C interface of an optional native MetalFX bridge (libvsupscale.dylib). No released build contains the
    // library, so Load() answers false and the GLSL upscaler (TaauBackend) is used. With one, it would be embedded in
    // MacDisplay.dll, extracted to <data>/MacDisplay/native/ and
    // loaded with NativeLibrary.Load (the pattern the GL counter mod used for libglcount.dylib).
    // All vsu_* calls happen on the GL render thread with the game's context current.
    public static unsafe class Native
    {
        // ------------------------------------------------------------ C structs (vsupscale.h)
        [StructLayout(LayoutKind.Sequential)]
        public struct Desc
        {
            public int InputWidth, InputHeight;   // render resolution (jittered scene + post at this size)
            public int OutputWidth, OutputHeight; // default framebuffer size in pixels
            public int Lag;                       // 1 (2 buffer sets) or 2 (3 sets; the measured default)
            public int MotionSource;              // 0 = library derives camera motion from depth; 1 = caller supplies RG16F (prev-cur, UV, GL y-up)
            public int DepthReversed;             // 0 for the game's standard GL depth
            public int ReactiveMask;              // 1 = caller supplies an R8 mask texture each frame
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct FrameIn
        {
            public uint ColorTex;      // GL_TEXTURE_2D, final LDR colour before GUI (Primary C0), input size. 0 = rendered into vsu_color_target_fbo
            public uint DepthTex;      // GL_TEXTURE_2D depth of the same frame (Primary's depth texture)
            public uint MotionTex;     // MotionSource == 1: GL_TEXTURE_2D RG16F, input size (Prepare's resolve output)
            public uint ReactiveTex;   // ReactiveMask == 1: GL_TEXTURE_2D R8, input size (Prepare's resolve output)
            public float JitterX, JitterY;           // input-pixel offsets applied this frame: ndc += 2*j/size
            public fixed float ViewProj[16];         // unjittered, column-major, this frame (MotionSource == 0 only)
            public fixed float PrevViewProj[16];     // unjittered, previous frame (MotionSource == 0 only)
            public int Reset;                        // 1 on first frame, cut/teleport, resize, settings change
        }

        // ------------------------------------------------------------ loading
        public static bool Available { get; private set; }
        /// <summary>Why the library isn't available (for .mefx stats and the dialog).</summary>
        public static string Reason { get; private set; } = "not loaded yet";

        static bool tried;
        static delegate* unmanaged<int> pIsSupported;
        static delegate* unmanaged<Desc*, IntPtr> pCreate;
        static delegate* unmanaged<byte*> pLastError;
        static delegate* unmanaged<IntPtr, void> pDestroy;
        static delegate* unmanaged<IntPtr, Desc*, int> pResize;
        static delegate* unmanaged<IntPtr, uint, float*, float*, void> pJitter;
        static delegate* unmanaged<IntPtr, uint> pColorTargetFbo;
        static delegate* unmanaged<IntPtr, FrameIn*, int> pSubmit;
        static delegate* unmanaged<IntPtr, uint> pAcquireOutput;
        static delegate* unmanaged<IntPtr, float*, float*, int*, void> pStats;

        /// <summary>Extracts and loads the library once. Safe to call repeatedly; never throws.</summary>
        public static bool Load()
        {
            if (tried) return Available;
            tried = true;
            try
            {
                byte[] bytes = ReadResource();
                if (bytes == null) { Reason = "this build has no " + Mefx.NativeResource; return false; }
                string hash = Fnv64(bytes).ToString("x16"); // content hash: a new build never reuses an old extracted file
                string dir = Path.Combine(Settings.Dir(Core.DataPath ?? Path.GetTempPath()), "native");
                Directory.CreateDirectory(dir);
                string path = Path.Combine(dir, $"libvsupscale-{hash}.dylib");
                if (!File.Exists(path))
                {
                    string tmp = path + ".tmp";
                    File.WriteAllBytes(tmp, bytes);
                    File.Move(tmp, path, true);
                }
                IntPtr h = NativeLibrary.Load(path);
                pIsSupported = (delegate* unmanaged<int>)NativeLibrary.GetExport(h, "vsu_is_supported");
                pCreate = (delegate* unmanaged<Desc*, IntPtr>)NativeLibrary.GetExport(h, "vsu_create");
                pLastError = (delegate* unmanaged<byte*>)NativeLibrary.GetExport(h, "vsu_last_error");
                pDestroy = (delegate* unmanaged<IntPtr, void>)NativeLibrary.GetExport(h, "vsu_destroy");
                pResize = (delegate* unmanaged<IntPtr, Desc*, int>)NativeLibrary.GetExport(h, "vsu_resize");
                pJitter = (delegate* unmanaged<IntPtr, uint, float*, float*, void>)NativeLibrary.GetExport(h, "vsu_jitter");
                pColorTargetFbo = (delegate* unmanaged<IntPtr, uint>)NativeLibrary.GetExport(h, "vsu_color_target_fbo");
                pSubmit = (delegate* unmanaged<IntPtr, FrameIn*, int>)NativeLibrary.GetExport(h, "vsu_submit");
                pAcquireOutput = (delegate* unmanaged<IntPtr, uint>)NativeLibrary.GetExport(h, "vsu_acquire_output");
                pStats = (delegate* unmanaged<IntPtr, float*, float*, int*, void>)NativeLibrary.GetExport(h, "vsu_stats");
                if (pIsSupported() == 0) { Reason = "MetalFX temporal scaling isn't supported on this Mac"; return false; }
                Available = true;
                Reason = null;
            }
            catch (Exception e)
            {
                Available = false;
                Reason = "couldn't load " + Mefx.NativeResource + ": " + e.Message;
                Core.Log("Temporal upscaling: " + Reason);
            }
            return Available;
        }

        static ulong Fnv64(byte[] b)
        {
            ulong h = 14695981039346656037UL;
            foreach (byte x in b) { h ^= x; h *= 1099511628211UL; }
            return h;
        }

        static byte[] ReadResource()
        {
            // the mod assembly carries the library; the boot copy (MacDisplay.Boot) looks it up there
            var asms = AppDomain.CurrentDomain.GetAssemblies()
                .Where(a => a.GetName().Name == "MacDisplay" || a == typeof(Native).Assembly);
            foreach (Assembly a in asms)
            {
                using var s = a.GetManifestResourceStream(Mefx.NativeResource);
                if (s == null) continue;
                using var ms = new MemoryStream();
                s.CopyTo(ms);
                return ms.ToArray();
            }
            return null;
        }

        // ------------------------------------------------------------ frozen wrappers (one per vsu_* call)
        /// <summary>vsu_create. IntPtr.Zero on failure (see LastError).</summary>
        public static IntPtr Create(Desc d) => Available ? pCreate(&d) : IntPtr.Zero;
        public static void Destroy(IntPtr u) { if (Available && u != IntPtr.Zero) pDestroy(u); }
        /// <summary>vsu_resize: recreate on window or scale change; the next submit must have Reset = 1.</summary>
        public static int Resize(IntPtr u, Desc d) => Available && u != IntPtr.Zero ? pResize(u, &d) : -1;
        /// <summary>vsu_jitter: Halton(2,3), ceil(8·ratio²) phases (min 8), input pixels in [-0.5, 0.5).</summary>
        public static void Jitter(IntPtr u, uint frameIndex, out float jx, out float jy)
        {
            float x = 0, y = 0;
            if (Available && u != IntPtr.Zero) pJitter(u, frameIndex, &x, &y);
            jx = x; jy = y;
        }
        /// <summary>vsu_color_target_fbo: optional zero-copy colour target (IOSurface BGRA8 rectangle).</summary>
        public static uint ColorTargetFbo(IntPtr u) => Available && u != IntPtr.Zero ? pColorTargetFbo(u) : 0;
        /// <summary>vsu_submit: copies inputs into this frame's IOSurfaces, fences, flushes, commits gated on a shared event. Never blocks.</summary>
        public static int Submit(IntPtr u, ref FrameIn f)
        {
            if (!Available || u == IntPtr.Zero) return -1;
            fixed (FrameIn* p = &f) return pSubmit(u, p);
        }
        /// <summary>vsu_acquire_output: GL_TEXTURE_RECTANGLE (output size, BGRA8) with the upscale from `lag`
        /// submissions ago; 0 for the first `lag` frames (draw the low-res colour bilinear instead).</summary>
        public static uint AcquireOutput(IntPtr u) => Available && u != IntPtr.Zero ? pAcquireOutput(u) : 0;
        public static void Stats(IntPtr u, out float waitMs, out float fxGpuMs, out int inFlight)
        {
            float w = 0, g = 0; int n = 0;
            if (Available && u != IntPtr.Zero) pStats(u, &w, &g, &n);
            waitMs = w; fxGpuMs = g; inFlight = n;
        }
        public static string LastError()
        {
            if (!Available || pLastError == null) return Reason;
            byte* s = pLastError();
            return s == null ? null : Marshal.PtrToStringUTF8((IntPtr)s);
        }
    }
}
