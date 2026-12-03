// Korean-only behaviour. Every change is guarded by global.language == "Korean";
// other languages produce the same results as the original code.
// Each edit is a small anchor in the decompiled text and belongs to exactly one group (groups.json).
// Without KOPATCH_* variables every group is applied and an anchor that does not occur the expected
// number of times aborts the whole script before anything is imported. With KOPATCH_GROUPS only the
// requested groups are applied (and any of them failing aborts); KOPATCH_MODE=probe only checks
// every group and reports (nothing is changed or saved). See FORMAT.md for the group rules and for
// the translation value formats that these edits require.
#load "support/common.csx"
using System;
using System.Linq;
using System.Collections.Generic;
using System.Text.RegularExpressions;
using Underanalyzer.Decompiler;
using UndertaleModLib.Compiler;
using UndertaleModLib.Models;

EnsureDataLoaded();
KoInit(System.IO.Path.GetDirectoryName(ScriptPath), true);
KoRecordGen8();

const string KO = "(global.language == \"Korean\")";
var order = new List<string>();
var edits = new Dictionary<string, List<(string Id, string Find, string Replacement, int Count)>>();

string Lf(string s) => s.Replace("\r\n", "\n");

void Sub(string entry, string id, string find, string replacement, int count = 1)
{
    if (edits.Values.Any(l => l.Any(x => x.Id == id)))
        throw new ScriptException("20-korean-code: duplicate edit id " + id);
    if (!edits.ContainsKey(entry))
    {
        edits[entry] = new List<(string Id, string Find, string Replacement, int Count)>();
        order.Add(entry);
    }
    edits[entry].Add((id, Lf(find), Lf(replacement), count));
}

// Inserts code on the lines after the anchor.
void After(string entry, string id, string anchor, string code, int count = 1)
    => Sub(entry, id, anchor, anchor + "\n" + code, count);

// Turns an expression into a Korean / original choice.
void Choose(string entry, string id, string originalExpr, string koreanExpr, int count = 1)
    => Sub(entry, id, originalExpr, "(" + KO + " ? (" + koreanExpr + ") : (" + originalExpr + "))", count);

// The separator between a number and a unit word: none in Korean.
string gap = "(" + KO + " ? \"\" : \" \")";

const string TEXT = "gml_GlobalScript_scr_text_related";
const string POPUP = "gml_GlobalScript_scr_popups_and_effects";
const string ITEMS = "gml_GlobalScript_scr_items";
const string SMART = "gml_GlobalScript_scr_smartones";
const string UIDRAW = "gml_Object_UI_Draw_64";
const string ALARM3 = "gml_Object_UI_Alarm_3";
const string MENUDRAW = "gml_Object_obj_menu_Draw_64";
const string AREADRAW = "gml_Object_manager_area_Draw_64";

// ---- Line spacing: Hangul ink is 11 px, the original pitch at UI scale 1 is 11.5 px.
Sub(TEXT, "sepsize",
    "return font_get_size(global.fontMain) + (global.SCALE * 1.5);",
    @"if (global.language == ""Korean"")
    {
        return max(font_get_size(global.fontMain) + (global.SCALE * 1.5), 13);
    }
    return font_get_size(global.fontMain) + (global.SCALE * 1.5);");

// ---- Key tokens: no automatic leading space, optional particle marker {withBatchim/withoutBatchim}.
Sub(TEXT, "keytoken",
    "    var start = \" \";",
    @"    if (global.language == ""Korean"")
    {
        var koName = string(textf_ord_to_char(arg2));
        var koInsert = ""["" + koName + ""]"";
        arg0 = string_delete(arg0, arg1, 3);
        var koRest = string_delete(arg0, 1, arg1 - 1);
        if (string_char_at(koRest, 1) == ""{"")
        {
            var koClose = string_pos(""}"", koRest);
            var koSlash = string_pos(""/"", koRest);
            if (koSlash > 1 && koClose > koSlash)
            {
                var koWith = string_copy(koRest, 2, koSlash - 2);
                var koWithout = string_copy(koRest, koSlash + 1, koClose - koSlash - 1);
                var koFinal = 0;
                var koCode = ord(string_char_at(koName, string_length(koName)));
                if (koCode >= 44032 && koCode <= 55203)
                {
                    var koJong = (koCode - 44032) % 28;
                    if (koJong == 8)
                    {
                        koFinal = 2;
                    }
                    else if (koJong != 0)
                    {
                        koFinal = 1;
                    }
                }
                else if (koCode >= 48 && koCode <= 57)
                {
                    if (koCode == 49 || koCode == 55 || koCode == 56)
                    {
                        koFinal = 2;
                    }
                    else if (koCode == 48 || koCode == 51 || koCode == 54)
                    {
                        koFinal = 1;
                    }
                }
                else if (string_length(koName) == 1)
                {
                    if (koName == ""L"" || koName == ""R"")
                    {
                        koFinal = 2;
                    }
                    else if (koName == ""M"" || koName == ""N"")
                    {
                        koFinal = 1;
                    }
                }
                else if (koName == ""L-Ctrl"" || koName == ""R-Ctrl"" || koName == ""Del"")
                {
                    koFinal = 2;
                }
                else if (koName == ""Tab"" || koName == ""Back"" || koName == ""Home"" || koName == ""PgUp"" || koName == ""PgDown"" || koName == ""Up"" || koName == ""Down"" || koName == ""L Stick"" || koName == ""R Stick"")
                {
                    koFinal = 1;
                }
                var koJosa = koWithout;
                if (koFinal == 1 || (koFinal == 2 && koWith != ""으로""))
                {
                    koJosa = koWith;
                }
                arg0 = string_delete(arg0, arg1, koClose);
                koInsert += koJosa;
            }
        }
        return string_insert(koInsert, arg0, arg1);
    }
    var start = "" "";");

// ---- Popup duration: Korean uses fewer spaces, so count characters (never shorter than the original rule).
Sub(TEXT, "readtime",
    "return 90 + (spaceAmount * 20);",
    @"if (global.language == ""Korean"")
    {
        var koCount = 0;
        for (var k = 1; k <= string_length(arg0); k++)
        {
            var koChar = string_char_at(arg0, k);
            if (koChar != "" "" && koChar != ""\n"")
            {
                koCount++;
            }
        }
        return max(90 + (spaceAmount * 20), 90 + (koCount * 7));
    }
    return 90 + (spaceAmount * 20);");

// ---- ItemUsed popup: name first, then the count. The stacked popup is rebuilt from
// the same head, so digits inside an item name are never rewritten.
After(POPUP, "itemused-build",
    "pstring += (\":\\n\" + string(arg1) + \" \" + dat.name);",
    @"        var koHead = """";
        if (global.language == ""Korean"")
        {
            koHead = textf_get_text(""UI.ini"", ""Pops"", ""ItemUsed"") + "":\n"" + dat.name + "" x"";
            pstring = koHead + string(arg1);
        }");
Sub(POPUP, "itemused-stack",
    "                        text = string_insert(string(counterCounter), text, start);\n                    }\n",
    "                        text = string_insert(string(counterCounter), text, start);\n                    }\n" +
    "                    if (global.language == \"Korean\")\n                    {\n                        text = koHead + string(counterCounter);\n                    }\n");

// ---- Crafting ingredient lines: name first, then have/need; only the count is coloured.
Sub(ITEMS, "ingredient-build",
    "                        ingString += ingDat.name;\n                    }\n",
    "                        ingString += ingDat.name;\n                    }\n" +
    "                    if (global.language == \"Korean\" && neededAmount != 0)\n                    {\n" +
    "                        ingString = ingDat.name + \" \" + string(haveAmount) + \"/\" + string(neededAmount);\n                    }\n");
Sub(ITEMS, "ingredient-draw",
    "                var ingParts = string_split(ingArray[i], \" \");\n                if (checkIndex >= UnknownEnum.Value_10000)\n",
    "                var ingParts = string_split(ingArray[i], \" \");\n" +
    "                var koCountLast = false;\n" +
    "                if (global.language == \"Korean\" && checkIndex < UnknownEnum.Value_10000)\n                {\n" +
    "                    if (dat.components[i][1] == 0)\n                    {\n                        ingParts = [ingArray[i]];\n                    }\n" +
    "                    else\n                    {\n                        koCountLast = true;\n                    }\n                }\n" +
    "                if (checkIndex >= UnknownEnum.Value_10000 || koCountLast)\n");

// ---- Number + unit word without a space (tiles, turns).
Sub(ITEMS, "light-radius", "string(dat.lightRadius) + \" \" + tilesString", "string(dat.lightRadius) + " + gap + " + tilesString");
Sub(ITEMS, "range", "dString + \" \" + tillyString", "dString + " + gap + " + tillyString", 2);
Sub(ITEMS, "burntime", "+ \" \" + turnsString);", "+ " + gap + " + turnsString);", 2);
Sub(UIDRAW, "companion-turns", "string(turnLimit) + \" \" + UI.turnsString", "string(turnLimit) + " + gap + " + UI.turnsString");
Sub(UIDRAW, "station-turns", "string(activeTurns) + \" \" + UI.turnsString", "string(activeTurns) + " + gap + " + UI.turnsString");
Sub(UIDRAW, "beast-tiles", "+ \" \" + tilesString;", "+ " + gap + " + tilesString;", 3);
Sub(UIDRAW, "beast-melee-tiles",
    "MdistStr = meleeDistString + \": \" + string(floor(dat.meleeDist)) + \" \";",
    "MdistStr = meleeDistString + \": \" + string(floor(dat.meleeDist)) + " + gap + ";");

// ---- The PERTURN / PERDAY words go in front of the value.
After(UIDRAW, "gauge-perturn",
    "stS += UI.perturnString;",
    @"                    if (global.language == ""Korean"")
                    {
                        stS = UI.perturnString + "" "";
                        if (stat != UnknownEnum.Value_4)
                        {
                            stS += (UI.wellbeingString + "" "");
                        }
                        if (lossGainNum >= 0)
                        {
                            stS += ""+"";
                        }
                        stS += (string(lossGainNum) + ""%"");
                    }");
Choose(UIDRAW, "sick-perturn",
    "\"\\n\" + UI.wellbeingString + \" -\" + string(sickValue) + \"% \" + UI.perturnString",
    "\"\\n\" + UI.perturnString + \" \" + UI.wellbeingString + \" -\" + string(sickValue) + \"%\"");
Choose(UIDRAW, "regen-perturn",
    "\"\\n\" + UI.wellbeingString + \" +\" + string(1) + \"% \" + UI.perturnString",
    "\"\\n\" + UI.perturnString + \" \" + UI.wellbeingString + \" +\" + string(1) + \"%\"");
Choose(UIDRAW, "swim-perturn",
    "\"\\n\" + textf_floatpercent(-player_get_swimloss()) + \" \" + UI.perturnString",
    "\"\\n\" + UI.perturnString + \" \" + textf_floatpercent(-player_get_swimloss())", 2);
Choose(UIDRAW, "stash-durloss",
    "durLossString + \": \" + durpos + \" \" + perdayString",
    "perdayString + \" \" + durLossString + \": \" + durpos");
Choose(UIDRAW, "stash-losschance",
    "lossChanceString + \": \" + textf_floatpercent(infos[3]) + \" \" + perdayString",
    "perdayString + \" \" + lossChanceString + \": \" + textf_floatpercent(infos[3])");

// ---- Wetness: the label goes in front of the percentage.
Choose(UIDRAW, "wetness",
    "string(wetHere * 100) + \"% \" + wetString",
    "wetString + \" \" + string(wetHere * 100) + \"%\"");

// ---- Turn countdown: <time of day><suffix>: n.
Choose(UIDRAW, "turn-till",
    "\"\\n\" + UI.turnTilString + \" \" + UI.daytimeString[goalPos] + \": \" + string(tLeft)",
    "\"\\n\" + UI.daytimeString[goalPos] + UI.turnTilString + \": \" + string(tLeft)");

// ---- Hard-coded English shown during normal play.
Sub(UIDRAW, "tutorial-seconds", "+ \"s\", global.c_UIgold2", "+ (" + KO + " ? \"초\" : \"s\"), global.c_UIgold2");
Choose(AREADRAW, "saving", "\"Saving.. \"", "\"저장 중.. \"");
Choose(AREADRAW, "updating-tiles", "\"Updating tiles.. \"", "\"타일 갱신 중.. \"");
Choose(MENUDRAW, "alpha", "\"Alpha: \"", "\"불투명도: \"");
Sub(MENUDRAW, "vkey-enter", "thisy - S, \"enter\", ", "thisy - S, (" + KO + " ? \"확인\" : \"enter\"), ");
Sub(MENUDRAW, "vkey-caps", "var capsString = \"caps\";", "var capsString = " + KO + " ? \"대/소\" : \"caps\";");

// ---- Quick key hint for the map item: label: [M].
Sub(ALARM3, "quickkey", "\" :[\" + chr(cursor.inputMap)", "(" + KO + " ? \": [\" : \" :[\") + chr(cursor.inputMap)");

// ---- Map labels are baked into the map image; fnt_debug has no Hangul.
Sub(SMART, "map-font",
    "else if (global.language == \"Russian\")",
    "else if (global.language == \"Russian\" || global.language == \"Korean\")");

// ---- The original loads the second side button's name from the first one's key.
After("gml_Object_UI_Create_0", "mouse-side2",
    "MBside2String = textf_get_text(\"Keys.ini\", \"Keys\", \"MouseSide1\");",
    "if (global.language == \"Korean\")\n{\n    MBside2String = textf_get_text(\"Keys.ini\", \"Keys\", \"MouseSide2\");\n}");

// ---- NPC dialogue box height. The original sizes the box with string_height_ext, but draws the
// text with its own word wrapper, which can use more lines and then hide under the reply buttons.
// The wrapper now returns the y of its last line, and in Korean the box is at least tall enough
// for it. (A struct member is used so that no new local variable is added to the draw event.)
Sub(TEXT, "dialogue-return",
    "        if (switchBack)\n        {\n            dialogue = false;\n            col = global.c_oldTerracotta;\n        }\n    }\n}",
    "        if (switchBack)\n        {\n            dialogue = false;\n            col = global.c_oldTerracotta;\n        }\n    }\n    return yy;\n}");
Sub(UIDRAW, "dialogue-capture",
    "textf_parse_dialogue(M.currentText, TX, TY, sep, w);",
    "M.koTextEnd = textf_parse_dialogue(M.currentText, TX, TY, sep, w);\n" +
    "            if (global.language == \"Korean\")\n            {\n                M.koDrawnText = M.currentText;\n            }");

// ---- NPC dialogue window placement. The window is 360 units wide and opens with its left edge at
// the screen centre, so at 1280x720 and UI scale 2 its right side (and the text) is off screen.
// In Korean it is moved inside the screen once for each new page (also after a resolution or UI
// scale change), after the page's real height is known. It is not moved while it is being dragged,
// and not again for the same page, so the player can still place it anywhere. A reply button can
// change the text later in the same event; the drawn text is compared so that the move waits for
// the next frame, when the height belongs to the new text. A window larger than the screen (UI
// scale 4 at 1280x720) is aligned to the left and top edges. Its width is not changed: a narrower
// window wraps into more lines and pushes the reply buttons below the screen.
After(UIDRAW, "dialogue-height",
    "M.HEIGHT = max(OLH + sprite_get_height(spr_ui_portrait_frames), string_height_ext(M.currentText, sep, w) + (FA * 2) + (6 * S));",
    @"            if (global.language == ""Korean"")
            {
                M.HEIGHT = max(M.HEIGHT, ((M.koTextEnd - M.Y) / global.SCALE) + 50);
                if (M.koDrawnText == M.currentText)
                {
                    if (!variable_struct_exists(M, ""koFitKey"") || M.koFitKey != (M.currentText + string(window_get_width()) + ""x"" + string(window_get_height()) + ""x"" + string(global.SCALE)))
                    {
                        M.koFitKey = M.currentText + string(window_get_width()) + ""x"" + string(window_get_height()) + ""x"" + string(global.SCALE);
                        if (!M.grabbed && window_get_width() > 0 && window_get_height() > 0)
                        {
                            M.X = clamp(M.X, 0, max(0, window_get_width() - (M.WIDTH * global.SCALE)));
                            M.Y = clamp(M.Y, 16 * global.SCALE, max(16 * global.SCALE, window_get_height() - (M.HEIGHT * global.SCALE)));
                        }
                    }
                }
            }");
// ---- Help box in the lower right corner. The quick bar is drawn after it and its top edge is
// about 33 units above the bottom of the screen, while the last text line ends 31 units above,
// so the bar covers the bottom of that line. In Korean the box is drawn 8 units higher (not at
// scales above 3, where the longest texts already reach the top of a 720p screen).
Sub(UIDRAW, "helpbox-lift",
    "var TTY = tty - (S * 3);",
    "var TTY = tty - (S * ((global.language == \"Korean\" && S <= 3) ? 11 : 3));");

// ---- Korean IME. The runner only positions the IME composition window and never turns the IME
// off, so with the IME in Hangul mode every game key opens a composition box at the top-left of
// the screen and the game does not receive the key. In Korean, the IME is detached from the game
// window except while the character name is being typed. imm32 handles and flags are passed as
// pointers (ty_string), which puts them in the integer argument registers; the unused return
// value is declared ty_real. No new local variable is added to the event.
//   ImmAssociateContext(hwnd, NULL)                 detach
//   ImmAssociateContextEx(hwnd, NULL, IACE_DEFAULT) restore (IACE_DEFAULT = 0x10)
// obj_menu defines editingName only when it is created on the main menu; the in-game pause
// menu and the death screen use the same object without it, so its existence must be checked.
After("gml_Object_cursor_Step_1", "korean-ime",
    "if (!global.GML)\n{\n    steam_update();\n}",
    @"if (!variable_global_exists(""koImeDetached""))
{
    global.koImeDetached = false;
}
if (global.koImeDetached != (global.language == ""Korean"" && !(instance_exists(obj_menu) && variable_instance_exists(obj_menu.id, ""editingName"") && obj_menu.editingName)))
{
    if (!variable_global_exists(""koImeOff""))
    {
        global.koImeOff = external_define(environment_get_variable(""SystemRoot"") + ""\\System32\\imm32.dll"", ""ImmAssociateContext"", dll_cdecl, ty_real, 2, ty_string, ty_string);
        global.koImeOn = external_define(environment_get_variable(""SystemRoot"") + ""\\System32\\imm32.dll"", ""ImmAssociateContextEx"", dll_cdecl, ty_real, 3, ty_string, ty_string, ty_string);
    }
    global.koImeDetached = !global.koImeDetached;
    if (global.koImeDetached)
    {
        external_call(global.koImeOff, window_handle(), ptr(0));
    }
    else
    {
        external_call(global.koImeOn, window_handle(), ptr(0), ptr(16));
    }
}");

// ---- Images registered by 15-images.csx (group images; miss-popup and flags require it).
Sub("gml_GlobalScript_scr_ai_related", "miss-popup",
    "(sprite_height * 0.8), spr_pop_miss, ",
    "(sprite_height * 0.8), (" + KO + " ? spr_pop_miss_ko : spr_pop_miss), ");
// Language submenu: the entry named Korean gets its own flag (the other entries are unchanged).
After(MENUDRAW, "flag-submenu",
    "flagpic = 6;\n                }",
    "                else if (LT == \"Korean\")\n                {\n                    flagpic = 9;\n                }");
// Main menu flag row: the extra flag is shown only while Korean is selected.
After(MENUDRAW, "flag-row",
    "draw_sprite_ext(spr_flags, j, flagx, flagy, S / 2, S / 2, 0, c_white, 0.65);\n                }",
    "                if (global.language == \"Korean\")\n                {\n" +
    "                    draw_sprite_ext(spr_flags, 9, (xPos + (7 * (S16 - S2))) - width - S16, yPos + S16 + S4, S / 2, S / 2, 0, c_white, 0.65);\n" +
    "                }");

// ---- Groups. Script 20 owns every group except font (10-font.csx) and images (15-images.csx).
var ownGroups = KoGroups.Where(g => g.Id != "font" && g.Id != "images").ToList();
var editGroup = new Dictionary<string, string>();
foreach (var g in ownGroups)
    foreach (var e in g.Edits)
    {
        if (editGroup.ContainsKey(e))
            throw new ScriptException($"20-korean-code: groups.json lists edit '{e}' twice");
        editGroup[e] = g.Id;
    }
foreach (var name in order)
    foreach (var e in edits[name])
        if (!editGroup.ContainsKey(e.Id))
            throw new ScriptException($"20-korean-code: edit '{e.Id}' belongs to no group (groups.json)");
foreach (var g in ownGroups)
    foreach (var e in g.Edits)
        if (!edits.Values.Any(l => l.Any(x => x.Id == e)))
            throw new ScriptException($"20-korean-code: group {g.Id} lists unknown edit '{e}'");

// ---- Decompile every entry once.
var context = new GlobalDecompileContext(Data);
var originalText = new Dictionary<string, string>();
foreach (var name in order)
{
    var code = Data.Code.ByName(name);
    if (code != null)
        originalText[name] = Lf(new DecompileContext(context, code, Data.ToolInfo.DecompilerSettings).DecompileToString());
}
var groupEntries = new Dictionary<string, List<string>>();
foreach (var g in ownGroups)
    groupEntries[g.Id] = order.Where(n => edits[n].Any(x => editGroup[x.Id] == g.Id)).ToList();

// ---- Markers that are already in the data (the data was patched before, or the game changed).
var foundMarkers = new List<string>();
var groupHasMarker = new HashSet<string>();
foreach (var g in ownGroups)
    foreach (var m in g.Markers)
        if (groupEntries[g.Id].Any(n => originalText.ContainsKey(n) && originalText[n].Contains(m)))
        {
            groupHasMarker.Add(g.Id);
            if (!foundMarkers.Contains(m)) foundMarkers.Add(m);
        }
KoRecordMarkers(null, null, foundMarkers);

// ---- Check every group on its own (group order). A group that passes is applied to the working
// texts, so that the next group is checked against what the build would see.
var status = new Dictionary<string, string>();
var detail = new Dictionary<string, string>();
var work = new Dictionary<string, string>(originalText);
foreach (var g in ownGroups)
{
    string st = "ok", dt = "";
    if (!KoWanted(g.Id))
    {
        st = "skipped-by-request";
    }
    else
    {
        if (groupHasMarker.Contains(g.Id))
        {
            st = "already-patched";
            dt = "already contains: " + string.Join(", ", g.Markers.Where(m => foundMarkers.Contains(m)));
        }
        if (st == "ok")
        {
            foreach (var r in g.Requires)
            {
                string why;
                bool ok;
                if (status.ContainsKey(r)) { ok = status[r] == "ok"; why = r + " is " + status[r]; }
                else ok = KoDependencyOk(r, out why);
                if (!ok) { st = "requires-failed"; dt = why; break; }
            }
        }
        if (st == "ok")
        {
            var trial = new Dictionary<string, string>(work);
            foreach (var name in order)
            {
                foreach (var e in edits[name])
                {
                    if (editGroup[e.Id] != g.Id) continue;
                    if (!trial.ContainsKey(name)) { st = "resource-missing"; dt = "code entry not found: " + name; break; }
                    string text = trial[name];
                    int found = 0;
                    for (int at = text.IndexOf(e.Find, StringComparison.Ordinal); at >= 0; at = text.IndexOf(e.Find, at + e.Find.Length, StringComparison.Ordinal))
                        found++;
                    if (found != e.Count)
                    {
                        st = found == 0 ? "anchor-missing" : "anchor-count";
                        dt = $"anchor '{e.Id}' in {name}: expected {e.Count} occurrence(s), found {found}";
                        break;
                    }
                    trial[name] = text.Replace(e.Find, e.Replacement);
                }
                if (st != "ok") break;
            }
            if (st == "ok") work = trial;
        }
    }
    status[g.Id] = st;
    detail[g.Id] = dt;
    KoRecordGroup(g.Id, st, dt);
}
{
    var touchedEntries = new HashSet<string>(ownGroups.Where(g => status[g.Id] == "ok").SelectMany(g => groupEntries[g.Id]));
    var entryRows = order.Select(n => (n, originalText.ContainsKey(n) ? KoSha256(originalText[n]) : null, touchedEntries.Contains(n))).ToList();
    KoUpdateReport(r =>
    {
        var arr = r["entries"] as System.Text.Json.Nodes.JsonArray ?? new System.Text.Json.Nodes.JsonArray();
        foreach (var row in entryRows)
        {
            foreach (var old in arr.Where(x => (string)x["name"] == row.Item1).ToList()) arr.Remove(old);
            arr.Add(new System.Text.Json.Nodes.JsonObject { ["name"] = row.Item1, ["origTextSha256"] = row.Item2, ["touched"] = row.Item3 });
        }
        r["entries"] = arr;
    });
}
KoRequireBuildable(ownGroups.Select(g => g.Id), "20-korean-code");

if (KoProbe())
{
    Console.WriteLine("20-korean-code: probe, " + ownGroups.Count(g => status[g.Id] == "ok") + " of " + ownGroups.Count + " groups can be applied (nothing changed)");
}
else
{
    // ---- Apply in file order (the checks above already passed; the counts are verified again).
    var results = new List<(string Entry, string Text)>();
    int total = 0;
    foreach (var name in order)
    {
        string text = originalText[name];
        int applied = 0;
        foreach (var e in edits[name])
        {
            if (!KoWanted(editGroup[e.Id])) continue;
            int found = 0;
            for (int at = text.IndexOf(e.Find, StringComparison.Ordinal); at >= 0; at = text.IndexOf(e.Find, at + e.Find.Length, StringComparison.Ordinal))
                found++;
            if (found != e.Count)
                throw new ScriptException($"20-korean-code: anchor '{e.Id}' in {name}: expected {e.Count} occurrence(s), found {found}");
            text = text.Replace(e.Find, e.Replacement);
            total++;
            applied++;
        }
        if (applied > 0) results.Add((name, text));
    }
    // ---- Remember what the data looked like before the edit (selfcheck.csx compares against it).
    KoWriteBaseline(true);
    // ---- Remember the original instructions of every edited entry (see the splice step below).
    var originals = new Dictionary<string, Snapshot>();
    foreach (var r in results)
        originals[r.Entry] = Take(Data.Code.ByName(r.Entry));

    var importGroup = new CodeImportGroup(Data);
    foreach (var r in results)
        importGroup.QueueReplace(r.Entry, r.Text);
    importGroup.Import();

    // ---- Splice. This game enables copy-on-write arrays, and a recompile changes array owner
    // markers (setowner) and some variable references in code that was not edited. So the final
    // code reuses every original instruction (with its owner marker) wherever the recompiled
    // code has the same instruction, and takes only the added instructions from the recompile.
    foreach (var r in results)
        Splice(Data.Code.ByName(r.Entry), originals[r.Entry]);
    KoRecordApplied(ownGroups.Where(g => KoWanted(g.Id)).Select(g => g.Id));
    Console.WriteLine($"20-korean-code: {total} edits in {results.Count} code entries");
}

// ---------------------------------------------------------------- splice helpers
class Snapshot
{
    public List<UndertaleModLib.Models.UndertaleInstruction> Code;
    public List<string> Keys;
    public uint Locals;
}

List<string> KeysOf(UndertaleCode code)
{
    var keys = Lf(code.Disassemble(Data.Variables, Data.CodeLocals?.For(code))).Split('\n')
        .Where(l => l.Length > 0 && !l.StartsWith(":[") && !l.StartsWith(".localvar") && !l.StartsWith("> "))
        .Select(l =>
        {
            if (Regex.IsMatch(l, @"^(b|bf|bt|pushenv|popenv) ")) return l.Substring(0, l.IndexOf(' '));
            if (l.StartsWith("push.s ")) return Regex.Replace(l, "@[0-9]+$", "");
            return l.Replace("[stacktop]builtin.", "[stacktop]self.");
        }).ToList();
    if (keys.Count != code.Instructions.Count)
        throw new ScriptException($"20-korean-code: disassembly of {code.Name.Content} has {keys.Count} lines for {code.Instructions.Count} instructions");
    return keys;
}

Snapshot Take(UndertaleCode code)
{
    return new Snapshot
    {
        Code = code.Instructions.ToList(),
        Keys = KeysOf(code),
        Locals = code.LocalsCount
    };
}

bool IsBranch(UndertaleInstruction i)
{
    var k = i.Kind.ToString();
    return k == "B" || k == "Bt" || k == "Bf" || k == "PushEnv" || k == "PopEnv";
}

// Splits a stream into core instructions and the owner-marker pairs that precede each of them.
(List<int> Core, List<List<int>> Prefix) SplitOwners(List<string> keys, string name)
{
    var core = new List<int>();
    var prefix = new List<List<int>>();
    var pending = new List<int>();
    for (int i = 0; i < keys.Count; i++)
    {
        if (i + 1 < keys.Count && keys[i].StartsWith("push.i ") && keys[i + 1] == "setowner.e")
        {
            pending.Add(i);
            pending.Add(i + 1);
            i++;
            continue;
        }
        core.Add(i);
        prefix.Add(pending);
        pending = new List<int>();
    }
    if (pending.Count > 0)
        throw new ScriptException("20-korean-code: owner marker at the end of " + name);
    return (core, prefix);
}

// Myers shortest edit script; returns for each index of b the matched index of a, or -1.
int[] MatchLines(List<string> a, List<string> b)
{
    int n = a.Count, m = b.Count, max = Math.Min(n + m, 20000);
    var v = new int[2 * max + 3];
    var trace = new List<int[]>();
    int found = -1;
    for (int d = 0; d <= max && found < 0; d++)
    {
        for (int k = -d; k <= d; k += 2)
        {
            int x = (k == -d || (k != d && v[max + 1 + k - 1] < v[max + 1 + k + 1])) ? v[max + 1 + k + 1] : v[max + 1 + k - 1] + 1;
            int y = x - k;
            while (x < n && y < m && a[x] == b[y]) { x++; y++; }
            v[max + 1 + k] = x;
            if (x >= n && y >= m) { found = d; break; }
        }
        var row = new int[2 * d + 1];
        Array.Copy(v, max + 1 - d, row, 0, 2 * d + 1);
        trace.Add(row);
    }
    if (found < 0)
        throw new ScriptException("20-korean-code: recompiled code differs too much from the original");
    var result = Enumerable.Repeat(-1, m).ToArray();
    int cx = n, cy = m;
    for (int d = found; d > 0; d--)
    {
        var prev = trace[d - 1];
        int ck = cx - cy;
        bool down = ck == -d || (ck != d && prev[ck - 1 + d - 1] < prev[ck + 1 + d - 1]);
        int pk = down ? ck + 1 : ck - 1;
        int px = prev[pk + d - 1], py = px - pk;
        int sx = down ? px : px + 1;
        while (cx > sx) { cx--; cy--; result[cy] = cx; }
        cx = px;
        cy = py;
    }
    while (cx > 0 && cy > 0) { cx--; cy--; result[cy] = cx; }
    return result;
}

int[] Positions(List<UndertaleInstruction> list)
{
    var pos = new int[list.Count + 1];
    for (int i = 0; i < list.Count; i++)
        pos[i + 1] = pos[i] + (int)list[i].CalculateInstructionSize();
    return pos;
}

void Splice(UndertaleCode code, Snapshot old)
{
    string name = code.Name.Content;
    var fresh = code.Instructions.ToList();
    var freshKeys = KeysOf(code);
    var o = SplitOwners(old.Keys, name);
    var p = SplitOwners(freshKeys, name);
    var match = MatchLines(o.Core.Select(i => old.Keys[i]).ToList(), p.Core.Select(i => freshKeys[i]).ToList());

    var used = new bool[o.Core.Count];
    foreach (var m in match)
        if (m >= 0) used[m] = true;
    for (int i = 0; i < used.Length; i++)
        if (!used[i] && o.Prefix[i].Count > 0)
            throw new ScriptException("20-korean-code: an edit removes an array owner marker in " + name);

    var final = new List<UndertaleInstruction>();
    var groupStart = new int[p.Core.Count];
    var mainOf = new List<int>(); // core index for main instructions, -1 for owner markers
    for (int j = 0; j < p.Core.Count; j++)
    {
        groupStart[j] = final.Count;
        if (match[j] >= 0)
        {
            foreach (var x in o.Prefix[match[j]]) { final.Add(old.Code[x]); mainOf.Add(-1); }
            final.Add(old.Code[o.Core[match[j]]]);
        }
        else
        {
            // Added code must not write into an array by index: such a write needs an owner
            // marker, and the recompiled markers are dropped here. Abort instead of dropping one.
            if (Regex.IsMatch(freshKeys[p.Core[j]], @"^(pop\.\S+ \[(array|multipush)|popaf\.|savearef\.|restorearef\.)|\[arraypopaf\]"))
                throw new ScriptException("20-korean-code: added code writes into an array by index in " + name);
            final.Add(fresh[p.Core[j]]);
        }
        mainOf.Add(j);
    }

    var freshPos = Positions(fresh);
    var coreAt = new Dictionary<int, int>();
    for (int j = 0; j < p.Core.Count; j++)
    {
        coreAt[freshPos[p.Core[j]]] = j;
        foreach (var x in p.Prefix[j]) coreAt[freshPos[x]] = j;
    }
    // Read every branch target from the recompiled code before any offset is rewritten.
    var targets = new Dictionary<int, int>();
    for (int j = 0; j < p.Core.Count; j++)
    {
        var ins = fresh[p.Core[j]];
        if (!IsBranch(ins) || ins.JumpOffsetPopenvExitMagic) continue;
        int where = freshPos[p.Core[j]] + ins.JumpOffset;
        if (where == freshPos[fresh.Count]) targets[j] = -1;
        else if (coreAt.TryGetValue(where, out var t)) targets[j] = t;
        else throw new ScriptException("20-korean-code: unresolved branch target in " + name);
    }

    // Function entry points follow the recompiled code, so code added at the very start of a
    // function stays inside it. Offsets are still those of the recompile at this point.
    var finalPos = Positions(final);
    foreach (var child in code.ChildEntries)
    {
        if (!coreAt.TryGetValue((int)(child.Offset / 4), out var j))
            throw new ScriptException("20-korean-code: unresolved entry point of " + child.Name.Content);
        child.Offset = (uint)(finalPos[groupStart[j]] * 4);
    }

    for (int i = 0; i < final.Count; i++)
    {
        if (mainOf[i] < 0 || !targets.TryGetValue(mainOf[i], out var t)) continue;
        int goal = t < 0 ? finalPos[final.Count] : finalPos[groupStart[t]];
        final[i].JumpOffset = goal - finalPos[i];
    }

    code.Instructions.Clear();
    foreach (var ins in final) code.Instructions.Add(ins);
    code.UpdateLength();
    // The recompiler counts one extra local for the entry itself; no edit adds a local there.
    code.LocalsCount = old.Locals;
}
