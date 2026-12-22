using System;
using OpenTK;

namespace MacDisplay.Metal
{
    /// <summary>
    /// The IBindingsContext for the explicit GL.LoadBindings at the first window. Answers exactly what the resolver
    /// patch answers (vsm_get_proc_address): the backend's function for every name OpenTK asks for (a logging
    /// trampoline for names outside the inventory), NULL for anything else, as Apple's GL does for a function it lacks.
    /// Never Apple's.
    /// </summary>
    public sealed class MetalBindingsContext : IBindingsContext
    {
        public int Ours, Null;
        public IntPtr GetProcAddress(string procName)
        {
            IntPtr p = Native.vsm_get_proc_address(procName);
            if (p != IntPtr.Zero) Ours++; else Null++;
            return p;
        }
    }
}
