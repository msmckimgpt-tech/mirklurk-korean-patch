// Shared helpers of the patch scripts (included with #load). This file is not a patch script.
// It reads patch/groups.json and the KOPATCH_* environment variables, and keeps the JSON report
// that the patch scripts, extract-english.csx and selfcheck.csx all write into (see FORMAT.md).
//   KOPATCH_MODE    build (default) | probe      probe never changes or saves the data
//   KOPATCH_GROUPS  comma list of group ids      only these groups (default: all); a requested group
//                                                that cannot be applied stops the build (strict)
//   KOPATCH_REPORT  path of the JSON report      merged by every script
// With none of the variables set the scripts behave like the original all-or-nothing patch.
using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Collections.Generic;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Nodes;
using UndertaleModLib.Models;

class KoGroup
{
    public string Id, Tier, DescKo, ImpactKo;
    public List<string> Requires = new List<string>();
    public List<string> Edits = new List<string>();
    public List<string> Markers = new List<string>();
}

string KoMode = "build";
HashSet<string> KoRequested = null; // null = every group
string KoReport = null;
string KoPatchDir = null;
List<KoGroup> KoGroups = new List<KoGroup>();

// patchDir: the folder that holds groups.json (patch/).
// patchScript: true for 10-font, 15-images and 20-korean-code. The first of them in a UndertaleModCli
// process starts a new report (and removes the baseline file); every later script, and the support
// scripts, add to it. A support script that runs first only marks the run, so that it keeps the report.
void KoInit(string patchDir, bool patchScript = false)
{
    KoPatchDir = patchDir;
    string mode = Environment.GetEnvironmentVariable("KOPATCH_MODE");
    if (!string.IsNullOrWhiteSpace(mode))
    {
        KoMode = mode.Trim().ToLowerInvariant();
        if (KoMode != "build" && KoMode != "probe")
            throw new ScriptException("KOPATCH_MODE must be build or probe: " + mode);
    }
    string rep = Environment.GetEnvironmentVariable("KOPATCH_REPORT");
    if (!string.IsNullOrWhiteSpace(rep)) KoReport = Path.GetFullPath(rep.Trim());

    if (string.IsNullOrEmpty(Environment.GetEnvironmentVariable("KOPATCH_RUN")))
    {
        Environment.SetEnvironmentVariable("KOPATCH_RUN", Guid.NewGuid().ToString("N"));
        if (patchScript && KoReport != null)
        {
            if (File.Exists(KoReport)) File.Delete(KoReport);
            if (File.Exists(KoReport + ".baseline.json")) File.Delete(KoReport + ".baseline.json");
            if (KoMode == "build") KoWriteBaseline(false);
        }
    }

    string path = Path.Combine(patchDir, "groups.json");
    if (!File.Exists(path))
        throw new ScriptException("groups.json not found: " + path);
    var root = JsonNode.Parse(File.ReadAllText(path, Encoding.UTF8));
    if ((int)root["schema"] != 1)
        throw new ScriptException("groups.json: unsupported schema");
    KoGroups.Clear();
    foreach (var g in root["groups"].AsArray())
    {
        var kg = new KoGroup { Id = (string)g["id"], Tier = (string)g["tier"], DescKo = (string)g["descKo"], ImpactKo = (string)g["impactKo"] };
        foreach (var x in g["requires"].AsArray()) kg.Requires.Add((string)x);
        foreach (var x in g["edits"].AsArray()) kg.Edits.Add((string)x);
        foreach (var x in g["markers"].AsArray()) kg.Markers.Add((string)x);
        if (KoGroups.Any(o => o.Id == kg.Id))
            throw new ScriptException("groups.json: duplicate group " + kg.Id);
        KoGroups.Add(kg);
    }
    foreach (var g in KoGroups)
        foreach (var r in g.Requires)
            if (KoGroups.All(o => o.Id != r))
                throw new ScriptException($"groups.json: group {g.Id} requires unknown group {r}");

    string list = Environment.GetEnvironmentVariable("KOPATCH_GROUPS");
    if (!string.IsNullOrWhiteSpace(list))
    {
        KoRequested = new HashSet<string>(list.Split(',').Select(s => s.Trim()).Where(s => s.Length > 0));
        foreach (var id in KoRequested)
            if (KoGroups.All(o => o.Id != id))
                throw new ScriptException("KOPATCH_GROUPS: unknown group " + id);
        // A build without a required group would be a Korean patch that does not work.
        if (KoMode == "build")
        {
            var missing = KoGroups.Where(g => g.Tier == "required" && !KoRequested.Contains(g.Id)).Select(g => g.Id).ToList();
            if (missing.Count > 0)
            {
                Console.WriteLine("KOPATCH-FAIL required groups not requested: " + string.Join(",", missing));
                throw new ScriptException("KOPATCH_GROUPS must include every required group; missing: " + string.Join(", ", missing));
            }
        }
    }
}

KoGroup KoGroupById(string id) => KoGroups.First(g => g.Id == id);
bool KoWanted(string id) => KoRequested == null || KoRequested.Contains(id);
bool KoProbe() => KoMode == "probe";

string KoSha256(string text)
{
    using (var sha = SHA256.Create())
        return string.Concat(sha.ComputeHash(new UTF8Encoding(false).GetBytes(text)).Select(b => b.ToString("X2")));
}

// ---------------------------------------------------------------- report
JsonObject KoLoadReport()
{
    if (KoReport != null && File.Exists(KoReport))
    {
        var node = JsonNode.Parse(File.ReadAllText(KoReport, Encoding.UTF8));
        if (node is JsonObject o) return o;
    }
    return new JsonObject { ["schema"] = 1 };
}

void KoSaveReport(JsonObject r)
{
    if (KoReport == null) return;
    Directory.CreateDirectory(Path.GetDirectoryName(KoReport));
    r["schema"] = 1;
    r["mode"] = KoMode;
    File.WriteAllText(KoReport, r.ToJsonString(new JsonSerializerOptions { WriteIndented = true, Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping }) + "\n", new UTF8Encoding(false));
}

void KoUpdateReport(Action<JsonObject> change)
{
    if (KoReport == null) return;
    var r = KoLoadReport();
    change(r);
    KoSaveReport(r);
}

// status: ok | anchor-missing | anchor-count | already-patched | resource-missing | requires-failed | skipped-by-request
void KoRecordGroup(string id, string status, string detail)
{
    Environment.SetEnvironmentVariable("KOPATCH_ST_" + id, status); // visible to the next script of this process
    Console.WriteLine($"KOPATCH-GROUP id={id} status={status}" + (string.IsNullOrEmpty(detail) ? "" : " detail=" + detail));
    KoUpdateReport(r =>
    {
        var arr = r["groups"] as JsonArray ?? new JsonArray();
        var keep = new List<JsonNode>();
        foreach (var n in arr) if ((string)n["id"] != id) keep.Add(n.DeepClone());
        keep.Add(new JsonObject { ["id"] = id, ["status"] = status, ["detail"] = detail ?? "" });
        var sorted = new JsonArray();
        foreach (var g in KoGroups) foreach (var n in keep) if ((string)n["id"] == g.Id) sorted.Add(n.DeepClone());
        r["groups"] = sorted;
    });
}

// Status written by an earlier script of this run (null if none).
string KoStatusOf(string id)
{
    string v = Environment.GetEnvironmentVariable("KOPATCH_ST_" + id);
    if (!string.IsNullOrEmpty(v)) return v;
    if (KoReport != null && File.Exists(KoReport))
        foreach (var n in KoLoadReport()["groups"]?.AsArray() ?? new JsonArray())
            if ((string)n["id"] == id) return (string)n["status"];
    return null;
}

void KoRecordApplied(IEnumerable<string> ids)
{
    KoUpdateReport(r =>
    {
        var set = new List<string>();
        foreach (var n in r["applied"]?.AsArray() ?? new JsonArray()) set.Add((string)n);
        foreach (var i in ids) if (!set.Contains(i)) set.Add(i);
        var arr = new JsonArray();
        foreach (var g in KoGroups) if (set.Contains(g.Id)) arr.Add(g.Id);
        r["applied"] = arr;
    });
}

void KoRecordGen8()
{
    var gi = Data.GeneralInfo;
    KoUpdateReport(r =>
    {
        r["gen8"] = new JsonObject
        {
            ["name"] = gi.Name?.Content,
            ["bytecode"] = (int)gi.BytecodeVersion,
            ["gm"] = $"{gi.Major}.{gi.Minor}.{gi.Release}.{gi.Build}"
        };
        if (r["applied"] == null) r["applied"] = new JsonArray();
    });
}

// Marker facts about the data as it was read (before this run changed anything).
void KoRecordMarkers(bool? hangulGlyphs, bool? missKo, IEnumerable<string> codeMarkers)
{
    KoUpdateReport(r =>
    {
        var m = r["markers"] as JsonObject ?? new JsonObject();
        if (m["hangulGlyphs"] == null) m["hangulGlyphs"] = false;
        if (m["missKo"] == null) m["missKo"] = false;
        if (hangulGlyphs.HasValue && hangulGlyphs.Value) m["hangulGlyphs"] = true;
        if (missKo.HasValue && missKo.Value) m["missKo"] = true;
        var list = new List<string>();
        foreach (var n in m["codeMarkers"]?.AsArray() ?? new JsonArray()) list.Add((string)n);
        if (codeMarkers != null) foreach (var c in codeMarkers) if (!list.Contains(c)) list.Add(c);
        var arr = new JsonArray();
        foreach (var c in list) arr.Add(c);
        m["codeMarkers"] = arr;
        r["markers"] = m;
    });
}

void KoSetStat(string key, JsonNode value)
{
    KoUpdateReport(r =>
    {
        var s = r["stats"] as JsonObject ?? new JsonObject();
        s[key] = value;
        r["stats"] = s;
    });
}

// Throws (after the statuses are in the report) when a requested group of a build cannot be applied.
void KoRequireBuildable(IEnumerable<string> ownIds, string script)
{
    if (KoProbe()) return;
    var bad = new List<string>();
    foreach (var id in ownIds)
    {
        if (!KoWanted(id)) continue;
        var st = KoStatusOf(id);
        if (st != "ok") bad.Add(id + "=" + st);
    }
    if (bad.Count > 0)
    {
        Console.WriteLine("KOPATCH-FAIL " + string.Join(" ", bad));
        throw new ScriptException($"{script}: requested groups cannot be applied: " + string.Join(", ", bad));
    }
}

// A group a later script depends on. Unknown (no earlier script ran) falls back to looking at the data.
bool KoDependencyOk(string id, out string why)
{
    why = null;
    if (!KoWanted(id)) { why = id + " is not requested"; return false; }
    string st = KoStatusOf(id);
    if (st == null)
    {
        if (id == "font")
        {
            var f = Data.Fonts.ByName("fnt_gui");
            if (f != null && f.Glyphs.Count(g => g.Character >= 0xAC00 && g.Character <= 0xD7A3) == 11172) return true;
        }
        else if (id == "images")
        {
            if (Data.Sprites.ByName("spr_pop_miss_ko") != null) return true;
        }
        why = id + " has not been applied";
        return false;
    }
    if (st != "ok") { why = id + " is " + st; return false; }
    return true;
}

// ---------------------------------------------------------------- unintended-change baseline
// Fingerprint of every code entry (instruction count and a hash of the normalized disassembly) and
// the size of the main resource lists. Written before a build changes anything; selfcheck.csx
// compares the patched file against it: entries that no group edits must not change.
Dictionary<string, int> KoResourceCounts()
{
    var d = new Dictionary<string, int>();
    d["code"] = Data.Code.Count;
    d["sprites"] = Data.Sprites.Count;
    d["fonts"] = Data.Fonts.Count;
    d["gameObjects"] = Data.GameObjects.Count;
    d["rooms"] = Data.Rooms.Count;
    d["sounds"] = Data.Sounds.Count;
    d["scripts"] = Data.Scripts.Count;
    d["backgrounds"] = Data.Backgrounds.Count;
    d["embeddedTextures"] = Data.EmbeddedTextures.Count;
    d["texturePageItems"] = Data.TexturePageItems.Count;
    return d;
}

JsonObject KoCodeFingerprints()
{
    var res = new JsonObject();
    foreach (var code in Data.Code)
    {
        string asm;
        try
        {
            var lines = code.Disassemble(Data.Variables, Data.CodeLocals?.For(code)).Replace("\r\n", "\n").Split('\n');
            var sb = new StringBuilder();
            foreach (var l in lines)
                sb.Append(l.StartsWith("push.s ") ? System.Text.RegularExpressions.Regex.Replace(l, "@[0-9]+$", "") : l).Append('\n');
            asm = sb.ToString();
        }
        catch (Exception ex) { asm = "disassembly failed: " + ex.GetType().Name; }
        res[code.Name.Content] = new JsonArray(code.Instructions.Count, KoSha256(asm).Substring(0, 16));
    }
    return res;
}

string KoBaselinePath() => KoReport == null ? null : KoReport + ".baseline.json";

// Counts are written by the first patch script of the run (before any group changed the data), the
// code fingerprints by 20-korean-code (no group touches code before it).
void KoWriteBaseline(bool withCode)
{
    if (KoReport == null) return;
    var path = KoBaselinePath();
    var b = File.Exists(path) ? (JsonNode.Parse(File.ReadAllText(path, Encoding.UTF8)) as JsonObject) : new JsonObject();
    if (b["counts"] == null)
    {
        var counts = new JsonObject();
        foreach (var kv in KoResourceCounts()) counts[kv.Key] = kv.Value;
        b["counts"] = counts;
    }
    if (withCode) b["code"] = KoCodeFingerprints();
    File.WriteAllText(path, b.ToJsonString(), new UTF8Encoding(false));
}
