using System;
using System.Runtime.InteropServices;

namespace MacDisplay
{
    [StructLayout(LayoutKind.Sequential)]
    public struct CGRect
    {
        public double X, Y, W, H;
        public CGRect(double x, double y, double w, double h) { X = x; Y = y; W = w; H = h; }
        public double MaxY => Y + H;
        public double MaxX => X + W;
        public override string ToString() => $"({X:0.#},{Y:0.#} {W:0.#}x{H:0.#})";
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct NSEdgeInsets { public double Top, Left, Bottom, Right; }

    /// <summary>
    /// Minimal Objective-C runtime bridge. On arm64 every objc_msgSend variant is the same symbol and
    /// struct returns go through the normal ABI, so one entry point with typed signatures is enough.
    /// Must only be called on the main thread (the game's render thread is the main thread on macOS).
    /// </summary>
    public static class Objc
    {
        const string Lib = "/usr/lib/libobjc.A.dylib";
        [DllImport(Lib)] static extern IntPtr sel_registerName(string name);
        [DllImport(Lib)] static extern IntPtr objc_getClass(string name);
        [DllImport(Lib, EntryPoint = "objc_msgSend")] static extern IntPtr P(IntPtr r, IntPtr s);
        [DllImport(Lib, EntryPoint = "objc_msgSend")] static extern IntPtr P_P(IntPtr r, IntPtr s, IntPtr a);
        [DllImport(Lib, EntryPoint = "objc_msgSend")] static extern void V_B(IntPtr r, IntPtr s, bool a);
        [DllImport(Lib, EntryPoint = "objc_msgSend")] static extern void V_UL(IntPtr r, IntPtr s, ulong a);
        [DllImport(Lib, EntryPoint = "objc_msgSend")] static extern void V_L(IntPtr r, IntPtr s, long a);
        [DllImport(Lib, EntryPoint = "objc_msgSend")] static extern void V_P(IntPtr r, IntPtr s, IntPtr a);
        [DllImport(Lib, EntryPoint = "objc_msgSend")] static extern void V_Rect_B(IntPtr r, IntPtr s, CGRect a, bool b);
        [DllImport(Lib, EntryPoint = "objc_msgSend")] static extern bool B(IntPtr r, IntPtr s);
        [DllImport(Lib, EntryPoint = "objc_msgSend")] static extern long L(IntPtr r, IntPtr s);
        [DllImport(Lib, EntryPoint = "objc_msgSend")] static extern double D(IntPtr r, IntPtr s);
        [DllImport(Lib, EntryPoint = "objc_msgSend")] static extern CGRect R(IntPtr r, IntPtr s);
        [DllImport(Lib, EntryPoint = "objc_msgSend")] static extern NSEdgeInsets I(IntPtr r, IntPtr s);

        static IntPtr Sel(string s) => sel_registerName(s);
        public static IntPtr Class(string name) => objc_getClass(name);

        public static IntPtr Send(IntPtr r, string s) => r == IntPtr.Zero ? IntPtr.Zero : P(r, Sel(s));
        public static IntPtr Send(IntPtr r, string s, IntPtr a) => r == IntPtr.Zero ? IntPtr.Zero : P_P(r, Sel(s), a);
        public static IntPtr NSString(string v) =>
            Send(Class("NSString"), "stringWithUTF8String:", Marshal.StringToCoTaskMemUTF8(v)); // tiny one-off leak, debug use only
        public static void Call(IntPtr r, string s) { if (r != IntPtr.Zero) P(r, Sel(s)); }
        public static void Call(IntPtr r, string s, bool a) { if (r != IntPtr.Zero) V_B(r, Sel(s), a); }
        public static void Call(IntPtr r, string s, ulong a) { if (r != IntPtr.Zero) V_UL(r, Sel(s), a); }
        public static void Call(IntPtr r, string s, long a) { if (r != IntPtr.Zero) V_L(r, Sel(s), a); }
        public static void CallPtr(IntPtr r, string s, IntPtr a) { if (r != IntPtr.Zero) V_P(r, Sel(s), a); }
        public static void Call(IntPtr r, string s, CGRect a, bool b) { if (r != IntPtr.Zero) V_Rect_B(r, Sel(s), a, b); }
        public static bool Bool(IntPtr r, string s) => r != IntPtr.Zero && B(r, Sel(s));
        public static long Long(IntPtr r, string s) => r == IntPtr.Zero ? 0 : L(r, Sel(s));
        public static double Double(IntPtr r, string s) => r == IntPtr.Zero ? 0 : D(r, Sel(s));
        public static CGRect Rect(IntPtr r, string s) => r == IntPtr.Zero ? default : R(r, Sel(s));
        public static bool Responds(IntPtr r, string s) => r != IntPtr.Zero && P_P(r, Sel("respondsToSelector:"), Sel(s)) != IntPtr.Zero;
        public static NSEdgeInsets Insets(IntPtr r, string s) =>
            r == IntPtr.Zero || P_P(r, Sel("respondsToSelector:"), Sel(s)) == IntPtr.Zero ? default : I(r, Sel(s));
    }
}
