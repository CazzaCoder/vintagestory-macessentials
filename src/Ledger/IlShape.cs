using System;
using System.Collections.Generic;
using System.Reflection;
using System.Reflection.Emit;
using System.Text;

namespace MacDisplay.Ledger
{
    /// <summary>
    /// a game method's code in a form that a plain rebuild of the game DLL doesn't change. The raw
    /// IL hash (Ledger.IlHash) includes metadata tokens, which differ in every rebuild: game 1.22.8 changed all eight raw
    /// hashes with no change to the code, so 8 of the 9 render savings turned themselves off. Here every instruction is
    /// written as its opcode name plus its operand resolved by meaning: fields, methods and types by full name and
    /// signature, strings by text, branch targets as instruction numbers, locals by type, exception clauses by kind and
    /// instruction numbers, plus the method's own signature. Any change to the signature, an instruction, an operand, a local or a clause changes the text, so a real code
    /// change still leaves the changes off. Anything that can't be read gives null (= no match).
    /// </summary>
    public static class IlShape
    {
        static readonly Dictionary<short, OpCode> Ops = BuildOps();

        static Dictionary<short, OpCode> BuildOps()
        {
            var d = new Dictionary<short, OpCode>();
            foreach (var f in typeof(OpCodes).GetFields(BindingFlags.Public | BindingFlags.Static))
                if (f.GetValue(null) is OpCode o) d[o.Value] = o;
            return d;
        }

        /// <summary>"s&lt;instructions&gt;-&lt;FNV-1a 64 of the text&gt;", or "none".</summary>
        public static string Hash(MethodBase m)
        {
            string t;
            try { t = Text(m, out int n); if (t == null) return "none"; return "s" + n + "-" + Fnv(t); }
            catch { return "none"; }
        }

        static string Fnv(string t)
        {
            ulong x = 14695981039346656037UL;
            foreach (byte b in Encoding.UTF8.GetBytes(t)) { x ^= b; x *= 1099511628211UL; }
            return x.ToString("x16");
        }

        public static string Text(MethodBase m, out int count)
        {
            count = 0;
            var body = m?.GetMethodBody();
            var il = body?.GetILAsByteArray();
            if (il == null) return null;
            var mod = m.Module;
            Type[] ta = m.DeclaringType != null && m.DeclaringType.IsGenericType ? m.DeclaringType.GetGenericArguments() : null;
            Type[] ma = m.IsGenericMethod ? m.GetGenericArguments() : null;

            // pass 1: where each instruction starts, so targets can be written as instruction numbers
            var index = new Dictionary<int, int>();
            int i = 0;
            while (i < il.Length)
            {
                index[i] = count++;
                if (!Read(il, ref i, out var op)) return null;
                int size = OperandSize(op, il, i);
                if (size < 0 || i + size > il.Length) return null;
                i += size;
            }
            index[il.Length] = count;
            string At(int offset) => index.TryGetValue(offset, out int n) ? "#" + n : null;

            var sb = new StringBuilder();
            // the method's own signature too: a changed parameter type would not change its instructions (ldarg.1 is ldarg.1)
            sb.Append("sig ").Append(m.IsStatic ? "static " : "instance ").Append(Describe(m)).Append('\n');
            foreach (var lv in body.LocalVariables) sb.Append("local ").Append(Name(lv.LocalType)).Append(lv.IsPinned ? " pinned" : "").Append('\n');
            foreach (var c in body.ExceptionHandlingClauses)
            {
                string a = At(c.TryOffset), b = At(c.TryOffset + c.TryLength), h = At(c.HandlerOffset), e = At(c.HandlerOffset + c.HandlerLength);
                if (a == null || b == null || h == null || e == null) return null;
                string extra = c.Flags == ExceptionHandlingClauseOptions.Clause ? Name(c.CatchType)
                    : c.Flags == ExceptionHandlingClauseOptions.Filter ? At(c.FilterOffset) : "";
                if (extra == null) return null;
                sb.Append("clause ").Append(c.Flags).Append(' ').Append(a).Append(' ').Append(b).Append(' ').Append(h).Append(' ').Append(e).Append(' ').Append(extra).Append('\n');
            }

            // pass 2: the instructions
            i = 0;
            while (i < il.Length)
            {
                Read(il, ref i, out var op);
                sb.Append(op.Name);
                switch (op.OperandType)
                {
                    case OperandType.InlineNone: break;
                    case OperandType.ShortInlineBrTarget: { string t = At(i + 1 + (sbyte)il[i]); if (t == null) return null; sb.Append(' ').Append(t); i += 1; break; }
                    case OperandType.InlineBrTarget: { string t = At(i + 4 + BitConverter.ToInt32(il, i)); if (t == null) return null; sb.Append(' ').Append(t); i += 4; break; }
                    case OperandType.ShortInlineI: case OperandType.ShortInlineVar: sb.Append(' ').Append(il[i]); i += 1; break;
                    case OperandType.InlineVar: sb.Append(' ').Append(BitConverter.ToUInt16(il, i)); i += 2; break;
                    case OperandType.InlineI: sb.Append(' ').Append(BitConverter.ToInt32(il, i)); i += 4; break;
                    case OperandType.InlineI8: sb.Append(' ').Append(BitConverter.ToInt64(il, i)); i += 8; break;
                    case OperandType.ShortInlineR: sb.Append(' ').Append(BitConverter.ToUInt32(il, i).ToString("x8")); i += 4; break;
                    case OperandType.InlineR: sb.Append(' ').Append(BitConverter.ToUInt64(il, i).ToString("x16")); i += 8; break;
                    case OperandType.InlineString: sb.Append(" \"").Append(mod.ResolveString(BitConverter.ToInt32(il, i)).Replace("\\", "\\\\").Replace("\n", "\\n")).Append('"'); i += 4; break;
                    case OperandType.InlineSig: sb.Append(" sig ").Append(Convert.ToHexString(mod.ResolveSignature(BitConverter.ToInt32(il, i)))); i += 4; break;
                    case OperandType.InlineField: case OperandType.InlineMethod: case OperandType.InlineType: case OperandType.InlineTok:
                        sb.Append(' ').Append(Describe(mod.ResolveMember(BitConverter.ToInt32(il, i), ta, ma))); i += 4; break;
                    case OperandType.InlineSwitch:
                    {
                        int n = BitConverter.ToInt32(il, i), end = i + 4 + 4 * n;
                        for (int k = 0; k < n; k++) { string t = At(end + BitConverter.ToInt32(il, i + 4 + 4 * k)); if (t == null) return null; sb.Append(' ').Append(t); }
                        i = end; break;
                    }
                    default: return null;
                }
                sb.Append('\n');
            }
            return sb.ToString();
        }

        static bool Read(byte[] il, ref int i, out OpCode op)
        {
            short v = il[i++];
            if (v == 0xFE) { if (i >= il.Length) { op = default; return false; } v = unchecked((short)(0xFE00 | il[i++])); }
            return Ops.TryGetValue(v, out op);
        }

        static int OperandSize(OpCode op, byte[] il, int i) => op.OperandType switch
        {
            OperandType.InlineNone => 0,
            OperandType.ShortInlineBrTarget or OperandType.ShortInlineI or OperandType.ShortInlineVar => 1,
            OperandType.InlineVar => 2,
            OperandType.InlineI8 or OperandType.InlineR => 8,
            OperandType.InlineSwitch => i + 4 <= il.Length ? 4 + 4 * BitConverter.ToInt32(il, i) : -1,
            _ => 4,
        };

        // Type names without assembly versions (FullName of a constructed generic names its arguments' assemblies, and
        // the game's version is in its assembly name, so 1.22.7 and 1.22.8 would differ)
        static string Name(Type t)
        {
            if (t == null) return "null";
            if (t.IsByRef) return Name(t.GetElementType()) + "&";
            if (t.IsPointer) return Name(t.GetElementType()) + "*";
            if (t.IsArray) return Name(t.GetElementType()) + "[" + new string(',', t.GetArrayRank() - 1) + "]";
            if (t.IsGenericParameter) return (t.DeclaringMethod != null ? "!!" : "!") + t.GenericParameterPosition;
            if (t.IsGenericType && !t.IsGenericTypeDefinition)
                return Name(t.GetGenericTypeDefinition()) + "<" + string.Join(",", Array.ConvertAll(t.GetGenericArguments(), Name)) + ">";
            return t.FullName ?? (t.Namespace + "." + t.Name);
        }

        static string Describe(MemberInfo mi) => mi switch
        {
            Type t => "type " + Name(t),
            FieldInfo f => "field " + Name(f.DeclaringType) + "::" + f.Name + " : " + Name(f.FieldType),
            MethodBase mb => "method " + Name(mb.DeclaringType) + "::" + mb.Name
                + (mb.IsGenericMethod ? "<" + string.Join(",", Array.ConvertAll(mb.GetGenericArguments(), Name)) + ">" : "")
                + "(" + string.Join(",", Array.ConvertAll(mb.GetParameters(), p => Name(p.ParameterType))) + ")"
                + (mb is MethodInfo r ? " : " + Name(r.ReturnType) : ""),
            null => "null",
            _ => mi.GetType().Name + " " + mi.Name,
        };
    }
}
