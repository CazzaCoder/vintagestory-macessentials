using System;
using System.IO;
using System.Runtime.InteropServices;

namespace MacDisplay.Metal
{
    /// <summary>P/Invoke surface of libvsmetal.dylib: the vsm_* functions of vsmetal/include/vsmetal.h (API version 2).</summary>
    public static unsafe class Native
    {
        const string Lib = "vsmetal";
        public const int ExpectedApiVersion = 2;

        [StructLayout(LayoutKind.Sequential)]
        public struct VsmWindowDesc
        {
            public IntPtr NsWindow, NsView, NsglContext, GlfwWindow;
            public int DepthBits, StencilBits;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct VsmStats
        {
            public ulong Frames, GlCalls, GlCallsOffMainThread, UnimplementedCalls, GlErrors;
            public ulong CommandBuffers, RenderPasses, Draws, SubDraws;
            public ulong PipelineStatesCreated, PipelineLookups;
            public ulong BufferRenames, BufferBytesUploaded, TextureBytesUploaded;
            public ulong SyncReadbacks;
            public ulong ShaderTranslations, ShaderCacheHits;
            public double GpuSeconds, NextDrawableSeconds;
            public ulong Presented, NilDrawables, OccludedSkips, ContextSwitches;
        }

        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        public delegate void LogCallback(int level, IntPtr line, IntPtr user);

        static IntPtr handle;
        public static string LoadedFrom;

        /// <summary>Set by MetalSwitch (the copy it unpacked into the data folder) before the first call.</summary>
        public static string DylibPath;

        /// <summary>The dylib, loaded from DylibPath only (never searched for, so a stray copy can't be picked up).</summary>
        public static IntPtr Handle
        {
            get
            {
                if (handle != IntPtr.Zero) return handle;
                if (string.IsNullOrEmpty(DylibPath) || !File.Exists(DylibPath)) throw new DllNotFoundException("libvsmetal.dylib not unpacked");
                LoadedFrom = DylibPath;
                return handle = NativeLibrary.Load(DylibPath);
            }
        }

        /// <summary>Loads the dylib now (so a load failure is seen before anything is patched).</summary>
        public static void Load() { _ = Handle; }

        static Native()
        {
            NativeLibrary.SetDllImportResolver(typeof(Native).Assembly, (name, assembly, path) => name == Lib ? Handle : IntPtr.Zero);
        }

        [DllImport(Lib)] public static extern int vsm_api_version();
        [DllImport(Lib)] public static extern int vsm_enabled();
        [DllImport(Lib)] public static extern int vsm_context_init();
        [DllImport(Lib)] public static extern void vsm_context_shutdown();
        [DllImport(Lib)] public static extern int vsm_set_identity_string([MarshalAs(UnmanagedType.LPUTF8Str)] string key, [MarshalAs(UnmanagedType.LPUTF8Str)] string value);
        [DllImport(Lib)] public static extern int vsm_set_limit(uint pname, double value);
        [DllImport(Lib)] public static extern void vsm_set_shader_cache_dir([MarshalAs(UnmanagedType.LPUTF8Str)] string path);
        [DllImport(Lib)] public static extern IntPtr vsm_get_proc_address([MarshalAs(UnmanagedType.LPUTF8Str)] string glName);
        [DllImport(Lib)] public static extern IntPtr vsm_get_proc_address(byte* glName);
        [DllImport(Lib)] public static extern int vsm_window_attach(ref VsmWindowDesc desc);
        [DllImport(Lib)] public static extern void vsm_window_detach(IntPtr glfwWindow);
        [DllImport(Lib)] public static extern void vsm_make_current(IntPtr glfwWindow);
        [DllImport(Lib)] public static extern IntPtr vsm_get_current();
        [DllImport(Lib)] public static extern void vsm_swap_buffers(IntPtr glfwWindow);
        [DllImport(Lib)] public static extern void vsm_set_swap_interval(int interval);
        [DllImport(Lib)] public static extern void vsm_window_set_swap_interval(IntPtr glfwWindow, int interval);
        [DllImport(Lib)] public static extern int vsm_window_get_framebuffer_size(IntPtr glfwWindow, out int width, out int height, out double contentsScale);
        [DllImport(Lib)] public static extern void vsm_set_colorspace([MarshalAs(UnmanagedType.LPUTF8Str)] string mode);
        [DllImport(Lib)] public static extern int vsm_copy_present_intervals(double* output, int max);
        [DllImport(Lib)] public static extern void vsm_window_set_backing_scale(IntPtr glfwWindow, double scale);
        [DllImport(Lib)] public static extern void vsm_get_stats(out VsmStats stats);
        [DllImport(Lib)] public static extern void vsm_reset_stats();
        [DllImport(Lib)] public static extern void vsm_set_log_level(int level);
        [DllImport(Lib)] public static extern void vsm_set_log_callback(IntPtr callback, IntPtr user);

        public static double[] PresentIntervals(int max = 16384)
        {
            double[] buffer = new double[max];
            fixed (double* p = buffer)
            {
                int n = vsm_copy_present_intervals(p, buffer.Length);
                Array.Resize(ref buffer, n);
                return buffer;
            }
        }
    }
}
