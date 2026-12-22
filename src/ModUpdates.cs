using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Threading.Tasks;
using Vintagestory.API.Common;
using Vintagestory.API.Config;

namespace MacDisplay
{
    /// <summary>
    /// Tells the player in chat which installed mods have a newer release on the Mod DB, with a link to each mod's
    /// page. The game itself never checks (its /moddb command only installs what you ask for). Runs once per game
    /// start, a few seconds after the first world loads, off the main thread; ".modupdates" runs it again on demand.
    /// One request lists the mods that have anything newer (api/updates), then one request per such mod picks the
    /// release that fits this game version (see ModUpdateLogic.Pick). What is sent: the installed mods' ids and
    /// versions, nothing else. Switch: CheckModUpdates (Ctrl+F9, or settings.json).
    /// </summary>
    public static class ModUpdates
    {
        const string ApiBase = "https://mods.vintagestory.at/api/";
        static readonly string[] BuiltIn = { "game", "creative", "survival" };
        static bool checkedThisStart, running;
        static HttpClient http;

        public static void OnWorldLoaded()
        {
            if (!Core.S.CheckModUpdates || checkedThisStart) return;
#if DEBUG_AIDS
            // scripted test and benchmark runs stay offline and keep chat clean; the "modupdates" script step runs it
            if (File.Exists(Path.Combine(Settings.Dir(Core.DataPath), "debug-script"))) return;
#endif
            checkedThisStart = true;
            World.Api?.Event.RegisterCallback(_ => Run(manual: false), 8000);
        }

        public static void Run(bool manual)
        {
            var api = World.Api;
            if (api == null || running) return;
            List<ModUpdateLogic.Installed> mods;
            try
            {
                mods = api.ModLoader.Mods
                    .Where(m => m?.Info != null && !string.IsNullOrEmpty(m.Info.ModID) && !string.IsNullOrEmpty(m.Info.Version) && !BuiltIn.Contains(m.Info.ModID))
                    .Select(m => new ModUpdateLogic.Installed { Id = m.Info.ModID, Version = m.Info.Version, Name = string.IsNullOrEmpty(m.Info.Name) ? m.Info.ModID : m.Info.Name })
                    .ToList();
            }
            catch (Exception e) { Core.Log("Mod update check: couldn't list mods: " + e.Message); return; }
            string game = Core.GameVersion; // GameVersion.ShortGameVersion is a const, compiled in as "1.22.7" (said "for game 1.22.7" on 1.22.8)
            bool single = api.IsSinglePlayer;
            running = true;
            Task.Run(async () =>
            {
                string error = null; var found = new List<ModUpdateLogic.Update>();
                try { found = await Check(mods, game); }
                catch (Exception e) { error = e is TaskCanceledException ? "the Mod DB didn't answer in time" : e.Message; }
                finally { running = false; }
                World.Api?.Event.EnqueueMainThreadTask(() => Report(found, mods.Count, game, single, manual, error), "macdisplay-modupdates");
            });
        }

        static async Task<List<ModUpdateLogic.Update>> Check(List<ModUpdateLogic.Installed> mods, string game)
        {
            http ??= NewClient();
            var candidates = new List<string>();
            foreach (string q in ModUpdateLogic.BulkQueries(mods))
                candidates.AddRange(ModUpdateLogic.ParseBulk(await http.GetStringAsync(ApiBase + "updates?mods=" + q)));
            var found = new List<ModUpdateLogic.Update>();
            foreach (string id in candidates.Distinct(StringComparer.OrdinalIgnoreCase))
            {
                var mine = mods.FirstOrDefault(m => string.Equals(m.Id, id, StringComparison.OrdinalIgnoreCase));
                if (mine == null) continue;
                try
                {
                    string json = await http.GetStringAsync(ApiBase + "mod/" + Uri.EscapeDataString(mine.Id));
                    if (!ModUpdateLogic.ParseMod(json, mine.Id, out var releases, out string name, out string url)) continue;
                    var pick = ModUpdateLogic.Pick(mine.Version, game, releases);
                    if (pick != null) found.Add(new ModUpdateLogic.Update { Id = mine.Id, Name = mine.Name != mine.Id || string.IsNullOrEmpty(name) ? mine.Name : name, From = mine.Version, To = pick.Version, Url = url });
                }
                catch (Exception e) { Core.Log($"Mod update check: {mine.Id} skipped: {e.Message}"); }
            }
            return found.OrderBy(u => u.Name, StringComparer.OrdinalIgnoreCase).ToList();
        }

        static HttpClient NewClient()
        {
            var c = new HttpClient { Timeout = TimeSpan.FromSeconds(15) };
            c.DefaultRequestHeaders.UserAgent.ParseAdd("MacEssentials/" + (typeof(ModUpdates).Assembly.GetName().Version?.ToString(3) ?? "0") + " (mod update check)");
            return c;
        }

        static void Report(List<ModUpdateLogic.Update> found, int checkedCount, string game, bool single, bool manual, string error)
        {
            if (error != null)
            {
                Core.Log("Mod update check failed: " + error);
                if (manual) World.Chat("Couldn't check for mod updates: " + error);
                return;
            }
            Core.Log($"Mod update check: {checkedCount} mods checked, {found.Count} with updates" + (found.Count > 0 ? ": " + string.Join(", ", found.Select(u => $"{u.Id} {u.From} -> {u.To}")) : ""));
            if (found.Count == 0)
            {
                if (manual) World.Chat($"All {checkedCount} installed mods are up to date for game {game}.");
                return;
            }
            var api = World.Api; if (api == null) return;
            api.ShowChatMessage("[Mac Essentials] " + World.Vtml(ModUpdateLogic.Header(found.Count, game, single)));
            foreach (var u in found) api.ShowChatMessage(World.Vtml(ModUpdateLogic.Line(u))); // Line has "->"
            if (!manual) api.ShowChatMessage("Check again with .modupdates, or turn these messages off in Ctrl+F9 (General tab).");
        }
    }
}
