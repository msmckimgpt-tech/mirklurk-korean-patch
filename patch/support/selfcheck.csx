// Re-reads a patched data.win and checks that the patch did what the report says and nothing else.
//   KOPATCH_REPORT         the report written by the build (required: entries, stats and the baseline file next to it)
//   KOPATCH_EXPECT_GROUPS  comma list of the groups that must be in the file (default: the report's "applied")
// Usage: UndertaleModCli.exe load <patched data.win> -s selfcheck.csx      (stdin closed, no -o)
// Checks (the result goes to the report as "selfcheck": {"ok", "failures", "checks"}):
//   1. the file loads again (it was written and parsed once more);
//   2. group font: fnt_gui has all 11,172 Hangul syllables and exactly the glyphs the build added;
//   3. group images: spr_pop_miss_ko has 21 frames and spr_flags 10; without the group neither changed;
//   4. every code marker of an applied group is in the patched code, none of a group that was not applied;
//   5. nothing else changed: every code entry that no group declared has the same instruction count and
//      normalized disassembly hash as before, the declared entries differ, and the resource lists have
//      the sizes the applied groups explain.
#load "common.csx"
using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Collections.Generic;
using System.Text.Json.Nodes;
using Underanalyzer.Decompiler;
using UndertaleModLib.Models;

EnsureDataLoaded();
KoInit(Path.GetFullPath(Path.Combine(Path.GetDirectoryName(ScriptPath), "..")));
if (KoReport == null || !File.Exists(KoReport))
    throw new ScriptException("selfcheck: KOPATCH_REPORT must name the report of the build");

var failures = new List<string>();
int checks = 0;
void Check(bool ok, string what)
{
    checks++;
    if (!ok) failures.Add(what);
}

var report = KoLoadReport();
var expect = new List<string>();
string expectEnv = Environment.GetEnvironmentVariable("KOPATCH_EXPECT_GROUPS");
if (!string.IsNullOrWhiteSpace(expectEnv))
    expect.AddRange(expectEnv.Split(',').Select(s => s.Trim()).Where(s => s.Length > 0));
else
    foreach (var n in report["applied"]?.AsArray() ?? new JsonArray()) expect.Add((string)n);
foreach (var id in expect)
    Check(KoGroups.Any(g => g.Id == id), "unknown group in the expected list: " + id);
bool Expected(string id) => expect.Contains(id);
var applied = new List<string>();
foreach (var n in report["applied"]?.AsArray() ?? new JsonArray()) applied.Add((string)n);
if (!string.IsNullOrWhiteSpace(expectEnv))
    Check(applied.OrderBy(x => x).SequenceEqual(expect.OrderBy(x => x)), "the build applied [" + string.Join(",", applied) + "] but [" + string.Join(",", expect) + "] was expected");

var stats = report["stats"] as JsonObject;
bool hangulBefore = (bool?)report["markers"]?["hangulGlyphs"] ?? false;
bool missKoBefore = (bool?)report["markers"]?["missKo"] ?? false;

// ---- 2. font
var font = Data.Fonts.ByName("fnt_gui");
Check(font != null, "fnt_gui not found");
if (font != null)
{
    int hangul = font.Glyphs.Count(g => g.Character >= 0xAC00 && g.Character <= 0xD7A3);
    if (Expected("font"))
    {
        Check(hangul == 11172, $"fnt_gui has {hangul} Hangul syllables, expected 11172");
        if (stats?["fontGlyphsBefore"] != null && stats?["fontGlyphsAdded"] != null)
            Check(font.Glyphs.Count == (int)stats["fontGlyphsBefore"] + (int)stats["fontGlyphsAdded"], $"fnt_gui has {font.Glyphs.Count} glyphs, expected {(int)stats["fontGlyphsBefore"]} + {(int)stats["fontGlyphsAdded"]}");
        Check(font.Glyphs.Select(g => (int)g.Character).Distinct().Count() == font.Glyphs.Count, "fnt_gui has duplicate glyphs");
        Check(font.Glyphs.Zip(font.Glyphs.Skip(1), (a, b) => a.Character < b.Character).All(x => x), "fnt_gui glyphs are not sorted");
        Check(font.Texture != null && font.Texture.TexturePage != null && font.Texture.TexturePage.TextureWidth == 2048 && font.Texture.TexturePage.TextureHeight == 2048, "fnt_gui texture page is not the 2048x2048 page");
    }
    else if (!hangulBefore)
        Check(hangul == 0, $"group font was not applied but fnt_gui has {hangul} Hangul syllables");
}

// ---- 3. images
var popKo = Data.Sprites.ByName("spr_pop_miss_ko");
var flags = Data.Sprites.ByName("spr_flags");
Check(flags != null, "spr_flags not found");
if (Expected("images"))
{
    Check(popKo != null && popKo.Textures.Count == 21, "spr_pop_miss_ko must have 21 frames");
    Check(flags != null && flags.Textures.Count == 10, "spr_flags must have 10 frames");
}
else
{
    if (!missKoBefore) Check(popKo == null, "group images was not applied but spr_pop_miss_ko exists");
    if (flags != null && !missKoBefore) Check(flags.Textures.Count == 9, $"group images was not applied but spr_flags has {flags.Textures.Count} frames");
}

// ---- 4. code markers
var entryNames = new List<string>();
var touched = new HashSet<string>();
foreach (var n in report["entries"]?.AsArray() ?? new JsonArray())
{
    entryNames.Add((string)n["name"]);
    if ((bool?)n["touched"] == true) touched.Add((string)n["name"]);
}
Check(entryNames.Count > 0, "the report lists no code entries");
var context = new GlobalDecompileContext(Data);
var text = new StringBuilder();
foreach (var name in entryNames)
{
    var code = Data.Code.ByName(name);
    Check(code != null, "code entry missing: " + name);
    if (code == null) continue;
    try { text.Append(new DecompileContext(context, code, Data.ToolInfo.DecompilerSettings).DecompileToString().Replace("\r\n", "\n")).Append('\n'); }
    catch (Exception ex) { Check(false, "cannot decompile " + name + ": " + ex.GetType().Name); }
}
string all = text.ToString();
foreach (var g in KoGroups)
{
    if (g.Id == "font" || g.Id == "images" || g.Markers.Count == 0) continue;
    foreach (var m in g.Markers)
    {
        bool present = all.Contains(m);
        if (Expected(g.Id)) Check(present, $"group {g.Id}: marker missing in the patched code: {m}");
        else if (!(report["markers"]?["codeMarkers"]?.AsArray().Any(x => (string)x == m) ?? false))
            Check(!present, $"group {g.Id} was not applied but its marker is in the code: {m}");
    }
}

// ---- 5. nothing else changed
string basePath = KoBaselinePath();
if (File.Exists(basePath))
{
    var baseline = JsonNode.Parse(File.ReadAllText(basePath, Encoding.UTF8));
    var counts = KoResourceCounts();
    var before = baseline["counts"].AsObject();
    int pageItems = (Expected("font") ? 1 : 0) + (Expected("images") ? 22 : 0);
    int textures = (Expected("font") ? 1 : 0) + (Expected("images") ? 1 : 0);
    foreach (var kv in counts)
    {
        int want = (int)before[kv.Key];
        if (kv.Key == "sprites" && Expected("images")) want += 1;
        if (kv.Key == "embeddedTextures") want += textures;
        if (kv.Key == "texturePageItems") want += pageItems;
        Check(kv.Value == want, $"resource count {kv.Key}: {kv.Value}, expected {want}");
    }
    var now = KoCodeFingerprints();
    var old = baseline["code"].AsObject();
    Check(old.Count == now.Count && old.All(p => now.ContainsKey(p.Key)), "the set of code entries changed");
    int same = 0;
    foreach (var p in old)
    {
        if (!now.ContainsKey(p.Key)) continue;
        bool equal = (int)p.Value[0] == (int)now[p.Key][0] && (string)p.Value[1] == (string)now[p.Key][1];
        if (touched.Contains(p.Key)) Check(!equal, "declared entry did not change: " + p.Key);
        else { Check(equal, "undeclared code entry changed: " + p.Key); if (equal) same++; }
    }
    Console.WriteLine($"selfcheck: {same} undeclared code entries unchanged, {touched.Count} declared entries changed");
}
else
{
    Check(false, "baseline file not found: " + basePath);
}

bool ok = failures.Count == 0;
var fail = new JsonArray();
foreach (var f in failures.Take(50)) fail.Add(f);
KoUpdateReport(r => r["selfcheck"] = new JsonObject { ["ok"] = ok, ["failures"] = fail.DeepClone(), ["checks"] = checks });
Console.WriteLine($"KOPATCH-SELFCHECK ok={ok.ToString().ToLowerInvariant()} checks={checks} failures={failures.Count}");
foreach (var f in failures.Take(20)) Console.WriteLine("KOPATCH-SELFCHECK failure=" + f);
