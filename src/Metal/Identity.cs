using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using OpenTK.Graphics.OpenGL;

namespace MacDisplay.Metal
{
    /// <summary>
    /// What glGetString and the limits report: Apple's GL as recorded on this Mac by the present spike
    /// (apple-gl-strings.txt, embedded in this assembly; VSMETAL_GL_STRINGS or the "glstrings" setting
    /// names another dump). Under GLFW_NO_API there is no GL context to ask at run time, so the recording is the source.
    /// GL_RENDERER is NOT pushed: core answers MTLDevice.name, which is exactly what Apple's GL returns on any Mac,
    /// while the recording's "Apple M4 Pro" is only right on this one.
    /// </summary>
    public static class Identity
    {
        public static int StringsSet, LimitsSet, LimitsRefused;

        public static void Apply(string path, Action<string> log)
        {
            string text;
            if (!string.IsNullOrEmpty(path)) text = File.ReadAllText(path);
            else
            {
                using Stream s = typeof(Identity).Assembly.GetManifestResourceStream("apple-gl-strings.txt");
                if (s == null) { log("identity: embedded apple-gl-strings.txt missing; core's built-in defaults stay"); return; }
                using var r = new StreamReader(s, Encoding.UTF8);
                text = r.ReadToEnd();
            }
            var ext = new List<string>();
            foreach (string raw in text.Split('\n'))
            {
                string line = raw.TrimEnd('\r');
                int eq = line.IndexOf('=');
                if (eq <= 0) continue;
                string key = line.Substring(0, eq), value = line.Substring(eq + 1);
                switch (key)
                {
                    case "GL_VENDOR": Set("vendor", value); break;
                    case "GL_VERSION": Set("version", value); break;
                    case "GL_SHADING_LANGUAGE_VERSION": Set("glsl_version", value); break;
                    case "GL_RENDERER": break; // see the class comment
                    default:
                        if (key.StartsWith("GL_EXTENSIONS[", StringComparison.Ordinal)) { ext.Add(value); break; }
                        // Limits are written with OpenTK's GetPName member names: GL_MaxTextureSize=16384.
                        if (key.StartsWith("GL_", StringComparison.Ordinal) && Enum.TryParse(key.Substring(3), out GetPName pname) &&
                            double.TryParse(value, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out double v))
                        {
                            // GL_MAX_VARYING_COMPONENTS is GL_INVALID_ENUM on Apple's core profile (recorded as 0); core refuses it too.
                            if (Native.vsm_set_limit((uint)pname, v) == 0) LimitsSet++; else LimitsRefused++;
                        }
                        break;
                }
            }
            if (ext.Count > 0) Set("extensions", string.Join(" ", ext));
            log($"identity: {StringsSet} strings ({ext.Count} extensions), {LimitsSet} limits set, {LimitsRefused} not served by core");
        }

        static void Set(string key, string value)
        {
            if (Native.vsm_set_identity_string(key, value) == 0) StringsSet++;
        }
    }
}
