using System;
using OpenTK.Windowing.Desktop;

namespace MacDisplay.Metal
{
    /// <summary>
    /// Stands in for OpenTK's GLFWGraphicsContext as NativeWindow.Context, one per window. GameWindow.SwapBuffers, the
    /// game's own Context.SwapBuffers(), NativeWindow.MakeCurrent and NativeWindow.VSync reach libvsmetal through it;
    /// GLFW's context functions are never called.
    /// </summary>
    public sealed class MetalGraphicsContext : IGLFWGraphicsContext
    {
        int swapInterval = -1; // unknown until set: the first assignment always reaches the backend
        public long Swaps, MakeCurrents;

        public MetalGraphicsContext(IntPtr glfwWindow) { WindowPtr = glfwWindow; }

        /// <summary>The GLFW Window*: what OpenTK passes as the share window, and the backend's name for the window.</summary>
        public IntPtr WindowPtr { get; }
        public bool IsCurrent => Native.vsm_get_current() == WindowPtr;
        public int SwapInterval
        {
            get => swapInterval < 0 ? 0 : swapInterval;
            set
            {
                // OpenTK's adaptive mode would set this every loop; the backend makes a repeated value free as well.
                if (value == swapInterval) return;
                swapInterval = value;
                Native.vsm_window_set_swap_interval(WindowPtr, value);
            }
        }
        public void SwapBuffers() { Swaps++; Native.vsm_swap_buffers(WindowPtr); if (this == Seam.MainContext) MetalSwitch.OnMainSwap(Swaps); }
        public void MakeCurrent() { MakeCurrents++; Native.vsm_make_current(WindowPtr); }
        /// <summary>
        /// No window current, as in GL: the backend keeps every window's GL state (core's per-window state block) and
        /// GLFW.GetCurrentContext answers null until a window is made current again.
        /// </summary>
        public void MakeNoneCurrent() { Native.vsm_make_current(IntPtr.Zero); }
    }
}
