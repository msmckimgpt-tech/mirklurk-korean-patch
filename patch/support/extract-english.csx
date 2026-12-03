// Rebuilds Languages\English\{UI,Items,Bestiary,Keys,Nature}.ini from data.win alone.
// The game writes these files at every boot with ini_write_string calls in gml_Room_rm_int_Create
// whose arguments are all constants or simple counters. A small stack machine evaluates the
// bytecode (push/call sequence), so the result does not depend on the decompiler. The files are
// what the game itself produces on a first boot (GameMaker ini semantics: keys keep their first
// position, a repeated key is overwritten in place; CRLF; no blank line between sections).
//
// Usage:  UndertaleModCli.exe load <data.win> -s extract-english.csx     (stdin closed, no -o)
//   KOPATCH_OUT      folder that receives UI.ini, Items.ini, Bestiary.ini, Keys.ini, Nature.ini (required)
//   KOPATCH_REPORT   optional JSON report; this script writes extractionComplete, extractionReasons, english
// The data is only read. The result is "incomplete" (extractionComplete=false, a KOPATCH-ENGLISH line
// with the reasons) when any ini_write_string that targets Languages/English cannot be evaluated, the
// writes are inside a branch or loop, English INI paths appear in other code, or an expected file is
// missing. Keys that could not be evaluated are left out of the files.
#load "common.csx"
using System;
using System.IO;
using System.Text;
using System.Linq;
using System.Collections.Generic;
using System.Text.Json.Nodes;
using UndertaleModLib.Models;

EnsureDataLoaded();
KoInit(Path.GetFullPath(Path.Combine(Path.GetDirectoryName(ScriptPath), "..")));
KoRecordGen8();

string outDir = Environment.GetEnvironmentVariable("KOPATCH_OUT");
if (string.IsNullOrWhiteSpace(outDir))
    throw new ScriptException("extract-english: KOPATCH_OUT is not set");
outDir = Path.GetFullPath(outDir.Trim());

const string RoomCode = "gml_Room_rm_int_Create";
string[] ExpectedFiles = { "UI.ini", "Items.ini", "Bestiary.ini", "Keys.ini", "Nature.ini" };
var reasons = new List<string>();

var code = Data.Code.ByName(RoomCode);
if (code == null)
{
    reasons.Add(RoomCode + " not found");
}

// file -> ordered sections -> ordered keys
var files = new Dictionary<string, List<KeyValuePair<string, List<KeyValuePair<string, string>>>>>();
var fileOrder = new List<string>();
string current = null;
bool currentUnknown = false;
bool currentDynamic = false;
var vars = new Dictionary<string, object>();
var stack = new Stack<object>();
int writes = 0, overwrites = 0, unresolved = 0, otherWrites = 0, dynamicWrites = 0, conditional = 0;

string Str(object o)
{
    if (o is string s) return s;
    if (o is DynPath) return null;
    if (o is double d) { if (d == Math.Floor(d) && Math.Abs(d) < 1e15) return ((long)d).ToString(); return d.ToString("R", System.Globalization.CultureInfo.InvariantCulture); }
    return null;
}
object Pop() { return stack.Count > 0 ? stack.Pop() : null; }
// A path that starts with a variable and ends with a known text: the loop that visits every language folder.
class DynPath { public string Tail; }
string Norm(string p) => p == null ? null : p.Replace('\\', '/');

void Write(string file, string sec, string key, string val)
{
    if (!files.ContainsKey(file)) { files[file] = new List<KeyValuePair<string, List<KeyValuePair<string, string>>>>(); fileOrder.Add(file); }
    var secs = files[file];
    int si = secs.FindIndex(p => p.Key == sec);
    if (si < 0) { secs.Add(new KeyValuePair<string, List<KeyValuePair<string, string>>>(sec, new List<KeyValuePair<string, string>>())); si = secs.Count - 1; }
    var keys = secs[si].Value;
    int ki = keys.FindIndex(p => p.Key == key);
    if (ki >= 0) { keys[ki] = new KeyValuePair<string, string>(key, val); overwrites++; }
    else keys.Add(new KeyValuePair<string, string>(key, val));
    writes++;
}

if (code != null)
{
    // Instruction positions (in 4-byte words), to see whether a write sits inside a branch or a loop.
    var ins = code.Instructions;
    var pos = new int[ins.Count + 1];
    for (int i = 0; i < ins.Count; i++) pos[i + 1] = pos[i] + (int)ins[i].CalculateInstructionSize();
    var spans = new List<(int From, int To)>();
    for (int i = 0; i < ins.Count; i++)
    {
        string kn0 = ins[i].Kind.ToString();
        if ((kn0 == "B" || kn0 == "Bt" || kn0 == "Bf") && !ins[i].JumpOffsetPopenvExitMagic)
        {
            int target = pos[i] + ins[i].JumpOffset;
            spans.Add((Math.Min(pos[i], target), Math.Max(pos[i], target)));
        }
    }

    // The functions declared inside the room code (like wadder) follow the main body; they are not run in order.
    int limit = int.MaxValue;
    foreach (var child in code.ChildEntries)
        limit = Math.Min(limit, (int)(child.Offset / 4));
    for (int idx = 0; idx < ins.Count && pos[idx] < limit; idx++)
    {
        var i = ins[idx];
        string kn = i.Kind.ToString();
        if (kn == "Push" || kn == "PushLoc" || kn == "PushGlb" || kn == "PushBltn" || kn == "PushI")
        {
            string t = i.Type1.ToString();
            if (t == "String") stack.Push(i.ValueString.Resource.Content);
            else if (t == "Int16") stack.Push((double)i.ValueShort);
            else if (t == "Int32") stack.Push((double)i.ValueInt);
            else if (t == "Int64") stack.Push((double)i.ValueLong);
            else if (t == "Double") stack.Push(i.ValueDouble);
            else if (t == "Boolean") stack.Push(i.ValueInt != 0 ? 1.0 : 0.0);
            else if (t == "Variable")
            {
                string vn = i.ValueVariable?.Name?.Content ?? "?";
                string full = (i.TypeInst.ToString().Contains("Global") ? "global." : "self.") + vn;
                stack.Push(vars.ContainsKey(full) ? vars[full] : null);
            }
            else stack.Push(null);
        }
        else if (kn == "Dup") { stack.Push(stack.Count > 0 ? stack.Peek() : null); }
        else if (kn == "Add")
        {
            var b = Pop(); var a = Pop();   // a is the left operand (pushed first)
            bool aOpen = a == null || a is DynPath, bOpen = b == null || b is DynPath;
            if (aOpen || bOpen)
            {
                // one side cannot be evaluated: keep the known text so that a language-folder path stays recognizable
                if ((a is string || a is DynPath) && (b is string || b is DynPath || b == null)) stack.Push(new DynPath { Tail = b as string });
                else if ((b is string || b is DynPath) && a == null) stack.Push(new DynPath { Tail = b as string });
                else stack.Push(null);
            }
            else if (a is string || b is string) stack.Push(Str(a) + Str(b));
            else stack.Push((double)a + (double)b);
        }
        else if (kn == "Cmp") { Pop(); Pop(); stack.Push(null); }
        else if (kn == "Not") { Pop(); stack.Push(null); }
        else if (kn == "Bf" || kn == "Bt") { Pop(); }
        else if (kn == "Pop")
        {
            var v = Pop();
            string vn = i.ValueVariable?.Name?.Content;
            if (vn != null)
            {
                string full = (i.TypeInst.ToString().Contains("Global") ? "global." : "self.") + vn;
                vars[full] = v;
            }
        }
        else if (kn == "Popz") { Pop(); }
        else if (kn == "Call")
        {
            string fn = i.ValueFunction?.Name?.Content ?? "?";
            int argc = i.ArgumentsCount;
            var args = new List<object>();
            for (int a = 0; a < argc; a++) args.Add(Pop());   // args[0] is the first argument
            object result = null;
            if (fn == "ini_open")
            {
                current = Norm(args.Count > 0 ? args[0] as string : null);
                currentDynamic = args.Count > 0 && args[0] is DynPath;
                currentUnknown = current == null && !currentDynamic;
                if (currentUnknown) reasons.Add("ini_open with an argument that cannot be evaluated");
            }
            else if (fn == "ini_close") { current = null; currentUnknown = false; currentDynamic = false; }
            else if (fn == "string" && args.Count > 0) { result = Str(args[0]); }
            else if (fn == "file_delete" && args.Count > 0 && Norm(args[0] as string) != null && Norm((string)args[0]).StartsWith("Languages/English/", StringComparison.OrdinalIgnoreCase))
            {
                string f = Norm((string)args[0]).Substring("Languages/English/".Length);
                files.Remove(f);
                fileOrder.Remove(f);
            }
            else if (fn == "ini_write_string")
            {
                if (currentDynamic)
                {
                    dynamicWrites++;   // fills keys that are missing in the language folders; not an English source
                }
                else if (currentUnknown || current == null)
                {
                    unresolved++;
                    reasons.Add("ini_write_string while no ini file with a known name is open");
                }
                else if (current.StartsWith("Languages/English/", StringComparison.OrdinalIgnoreCase))
                {
                    string f = current.Substring("Languages/English/".Length);
                    string sec = args.Count > 0 ? Str(args[0]) : null, key = args.Count > 1 ? Str(args[1]) : null, val = args.Count > 2 ? args[2] as string : null;
                    if (sec == null || key == null || val == null)
                    {
                        unresolved++;
                        if (unresolved <= 5) reasons.Add($"unresolved ini_write_string in {f} (section={sec ?? "?"}, key={key ?? "?"})");
                    }
                    else
                    {
                        if (spans.Any(s => s.From < pos[idx] && pos[idx] < s.To)) conditional++;
                        Write(f, sec, key, val);
                    }
                }
                else otherWrites++;
            }
            stack.Push(result);
        }
    }
}
if (conditional > 0) reasons.Add($"{conditional} English writes sit inside a branch or loop");

// English INI paths used by other code would mean the writes are split over several entries.
var elsewhere = new List<string>();
foreach (var c in Data.Code)
{
    if (c.Name.Content == RoomCode || c.ParentEntry != null) continue;
    foreach (var i in c.Instructions)
        if (i.Kind.ToString() == "Push" && i.Type1.ToString() == "String" && i.ValueString?.Resource != null
            && Norm(i.ValueString.Resource.Content).StartsWith("Languages/English/", StringComparison.OrdinalIgnoreCase))
        {
            elsewhere.Add(c.Name.Content);
            break;
        }
}
if (elsewhere.Count > 0) reasons.Add("English INI path used outside " + RoomCode + ": " + string.Join(", ", elsewhere.Take(5)));
if (unresolved > 0) reasons.Add($"{unresolved} ini_write_string calls could not be evaluated");

Directory.CreateDirectory(outDir);
var stats = new JsonObject();
foreach (var f in ExpectedFiles)
{
    if (!files.ContainsKey(f) || files[f].Sum(s => s.Value.Count) == 0)
        reasons.Add("expected file is missing or empty: " + f);
}
foreach (var f in fileOrder)
{
    var sb = new StringBuilder();
    int n = 0;
    foreach (var sec in files[f])
    {
        sb.Append('[').Append(sec.Key).Append("]\r\n");
        foreach (var kv in sec.Value) { sb.Append(kv.Key).Append("=\"").Append(kv.Value).Append("\"\r\n"); n++; }
    }
    File.WriteAllBytes(Path.Combine(outDir, f), new UTF8Encoding(false).GetBytes(sb.ToString()));
    stats[f] = new JsonObject { ["sections"] = files[f].Count, ["keys"] = n };
}
bool complete = reasons.Count == 0;
var reasonArr = new JsonArray();
foreach (var r in reasons.Distinct()) reasonArr.Add(r);
KoUpdateReport(r =>
{
    r["extractionComplete"] = complete;
    r["extractionReasons"] = reasonArr.DeepClone();
    r["english"] = new JsonObject { ["files"] = stats, ["writes"] = writes, ["overwrites"] = overwrites, ["unresolved"] = unresolved, ["otherWrites"] = otherWrites, ["dynamicWrites"] = dynamicWrites };
});
Console.WriteLine($"KOPATCH-ENGLISH complete={complete.ToString().ToLowerInvariant()} files={fileOrder.Count} writes={writes} overwrites={overwrites} unresolved={unresolved}");
foreach (var r in reasons.Distinct()) Console.WriteLine("KOPATCH-ENGLISH reason=" + r);
