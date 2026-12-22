using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;

namespace MacDisplay
{
    /// <summary>
    /// The decisions behind the mod update check, with no game types so it can be tested on its own: version
    /// ordering, which Mod DB release counts as an update for this player, and the chat text.
    /// </summary>
    public static class ModUpdateLogic
    {
        public sealed class Installed { public string Id, Version, Name; }
        public sealed class Release { public string Version; public List<string> GameVersions = new(); }
        public sealed class Update { public string Id, Name, From, To, Url; }

        /// <summary>Semantic-version order: 1.2.10 after 1.2.9, 2.0.0-rc.1 before 2.0.0, dev.33 after dev.29.
        /// Lenient about what mods actually ship: a leading "v", missing parts ("1.2"), build metadata ("+abc").</summary>
        public static int Compare(string a, string b)
        {
            Split(a, out var ca, out var pa); Split(b, out var cb, out var pb);
            for (int i = 0; i < Math.Max(ca.Length, cb.Length); i++)
            {
                long x = i < ca.Length ? ca[i] : 0, y = i < cb.Length ? cb[i] : 0;
                if (x != y) return x < y ? -1 : 1;
            }
            if (pa.Length == 0 || pb.Length == 0) return pa.Length == pb.Length ? 0 : pa.Length == 0 ? 1 : -1; // a release beats its pre-releases
            for (int i = 0; i < Math.Min(pa.Length, pb.Length); i++)
            {
                bool na = long.TryParse(pa[i], out long x), nb = long.TryParse(pb[i], out long y);
                int c = na && nb ? x.CompareTo(y) : na ? -1 : nb ? 1 : string.CompareOrdinal(pa[i], pb[i]);
                if (c != 0) return c < 0 ? -1 : 1;
            }
            return pa.Length.CompareTo(pb.Length);
        }

        static void Split(string v, out long[] core, out string[] pre)
        {
            v = (v ?? "").Trim();
            if (v.StartsWith("v", StringComparison.OrdinalIgnoreCase)) v = v.Substring(1);
            int plus = v.IndexOf('+'); if (plus >= 0) v = v.Substring(0, plus);
            int dash = v.IndexOf('-');
            string c = dash >= 0 ? v.Substring(0, dash) : v, p = dash >= 0 ? v.Substring(dash + 1) : "";
            core = c.Split('.').Select(s => long.TryParse(s, out long n) ? n : 0).ToArray();
            pre = p.Length == 0 ? Array.Empty<string>() : p.Split('.');
        }

        public static bool IsPreRelease(string v) => (v ?? "").Split('+')[0].Contains('-');

        /// <summary>"1.22.7" and "1.22.0-pre.1" → "1.22": mods made for one patch of a game version load on the others.</summary>
        public static string MajorMinor(string gameVersion)
        {
            var parts = (gameVersion ?? "").Split('-')[0].Split('.');
            return parts.Length >= 2 ? parts[0] + "." + parts[1] : gameVersion ?? "";
        }

        /// <summary>
        /// The release to tell the player about, or null. It has to be newer than the installed one and made for the
        /// running game version (same major.minor, so a 1.23 preview build is never offered on 1.22). Someone on a
        /// stable version is only offered stable versions; someone already on a pre-release is offered anything newer.
        /// </summary>
        public static Release Pick(string installedVersion, string gameVersion, IEnumerable<Release> releases)
        {
            string mm = MajorMinor(gameVersion);
            bool stableOnly = !IsPreRelease(installedVersion);
            Release best = null;
            foreach (var r in releases)
            {
                if (string.IsNullOrEmpty(r.Version) || Compare(r.Version, installedVersion) <= 0) continue;
                if (stableOnly && IsPreRelease(r.Version)) continue;
                if (!r.GameVersions.Any(g => MajorMinor(g) == mm)) continue;
                if (best == null || Compare(r.Version, best.Version) > 0) best = r;
            }
            return best;
        }

        /// <summary>The "mods" value for api/updates: "id@version,id@version", in groups small enough for one URL.</summary>
        public static List<string> BulkQueries(IEnumerable<Installed> mods, int perRequest = 50)
        {
            var list = mods.Select(m => Uri.EscapeDataString(m.Id) + "@" + Uri.EscapeDataString(m.Version)).ToList();
            var outp = new List<string>();
            for (int i = 0; i < list.Count; i += perRequest) outp.Add(string.Join(",", list.Skip(i).Take(perRequest)));
            return outp;
        }

        /// <summary>Mod ids the Mod DB says have a newer release of any kind (api/updates: "updates" is an object, or [] when there are none).</summary>
        public static List<string> ParseBulk(string json)
        {
            using var doc = JsonDocument.Parse(json);
            var ids = new List<string>();
            if (doc.RootElement.TryGetProperty("updates", out var u) && u.ValueKind == JsonValueKind.Object)
                foreach (var p in u.EnumerateObject()) ids.Add(p.Name);
            return ids;
        }

        /// <summary>Reads api/mod/&lt;id&gt;: the releases published under this mod id, the mod's name and its page address.</summary>
        public static bool ParseMod(string json, string modId, out List<Release> releases, out string name, out string url)
        {
            releases = new List<Release>(); name = null; url = null;
            using var doc = JsonDocument.Parse(json);
            if (!doc.RootElement.TryGetProperty("mod", out var mod) || mod.ValueKind != JsonValueKind.Object) return false;
            name = Str(mod, "name");
            string alias = Str(mod, "urlalias");
            url = !string.IsNullOrEmpty(alias) ? "https://mods.vintagestory.at/" + Uri.EscapeDataString(alias)
                : mod.TryGetProperty("assetid", out var aid) ? "https://mods.vintagestory.at/show/mod/" + aid.ToString() : null;
            if (mod.TryGetProperty("releases", out var rels) && rels.ValueKind == JsonValueKind.Array)
                foreach (var r in rels.EnumerateArray())
                {
                    // one Mod DB page can hold several mod ids (a library next to the mod); only this id's files count
                    string rid = Str(r, "modidstr");
                    if (!string.IsNullOrEmpty(rid) && !string.Equals(rid, modId, StringComparison.OrdinalIgnoreCase)) continue;
                    var rel = new Release { Version = Str(r, "modversion") };
                    if (r.TryGetProperty("tags", out var tags) && tags.ValueKind == JsonValueKind.Array)
                        foreach (var t in tags.EnumerateArray()) if (t.ValueKind == JsonValueKind.String) rel.GameVersions.Add(t.GetString());
                    releases.Add(rel);
                }
            return url != null;
        }

        static string Str(JsonElement e, string prop) => e.TryGetProperty(prop, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;

        public static string Escape(string s) => (s ?? "").Replace("<", "&lt;").Replace(">", "&gt;"); // VTML decodes &lt; and &gt; but not &amp;, so a bare & stays

        /// <summary>One chat line per mod: the name is a link to its Mod DB page.</summary>
        public static string Line(Update u) => $"<a href=\"{u.Url}\">{Escape(u.Name)}</a>: {Escape(u.From)} -&gt; {Escape(u.To)}";

        public static string Header(int count, string gameVersion, bool singlePlayer) =>
            (count == 1 ? "1 installed mod has an update" : count + " installed mods have updates") + $" for game {gameVersion}. Click a name to open its Mod DB page." +
            (singlePlayer ? "" : " On a server, check which versions the server runs before you update.");
    }
}
