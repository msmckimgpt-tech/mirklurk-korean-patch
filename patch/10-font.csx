// Group "font" (required): adds Galmuri11 Hangul glyphs (OFL 1.1) to fnt_gui on a new 2048x2048 texture page.
// The original fnt_gui region is composited from the user's own data.win; the shipped
// atlas (assets/font/hangul.png) contains no game data. Map labels, which use fnt_debug,
// are redirected to fnt_gui by 20-korean-code.csx (group map-font).
// KOPATCH_MODE / KOPATCH_GROUPS / KOPATCH_REPORT: see support/common.csx and FORMAT.md.
#load "support/common.csx"
using System;
using System.IO;
using System.Linq;
using System.Collections.Generic;
using System.Globalization;
using UndertaleModLib.Util;
using ImageMagick;

EnsureDataLoaded();
KoInit(Path.GetDirectoryName(ScriptPath), true);
KoRecordGen8();

const string GroupId = "font";
string assetDir = Path.GetFullPath(Path.Combine(Path.GetDirectoryName(ScriptPath), "..", "assets", "font"));
string atlasPath = Path.Combine(assetDir, "hangul.png");
string tablePath = Path.Combine(assetDir, "hangul.tsv");
var font = Data.Fonts.ByName("fnt_gui");
bool hangulBefore = font != null && font.Glyphs.Any(g => g.Character >= 0xAC00 && g.Character <= 0xD7A3);
KoRecordMarkers(hangulBefore, null, null);

// ---- Check everything before touching any data. Returns the status and fills the work items.
string status = "ok", detail = "";
UndertaleTextureGroupInfo group = null;
var added = new List<UndertaleFont.Glyph>();
MagickImage atlas = null;
TextureWorker worker = null;
UndertaleTexturePageItem oldItem = null;
if (!KoWanted(GroupId))
{
    status = "skipped-by-request";
}
else if (!File.Exists(atlasPath) || !File.Exists(tablePath))
{
    status = "resource-missing"; detail = "font assets not found in " + assetDir;
}
else if (font == null)
{
    status = "resource-missing"; detail = "fnt_gui not found";
}
else if (hangulBefore)
{
    status = "already-patched"; detail = "fnt_gui already has Hangul glyphs";
}
else
{
    group = Data.TextureGroupInfo.ByName("gui");
    if (group == null)
    {
        status = "resource-missing"; detail = "texture group 'gui' not found";
    }
}
if (status == "ok" && KoWanted(GroupId))
{
    // Parse and validate the glyph table.
    var existing = new HashSet<int>(font.Glyphs.Select(g => (int)g.Character));
    int minY = int.MaxValue;
    foreach (var line in File.ReadAllLines(tablePath))
    {
        if (line.Length == 0) continue;
        var v = line.Split('\t').Select(x => int.Parse(x, CultureInfo.InvariantCulture)).ToArray();
        if (v.Length != 7)
            throw new ScriptException("10-font: bad table row: " + line);
        if (!existing.Add(v[0]))
        {
            if (added.Any(g => g.Character == v[0]))
                throw new ScriptException($"10-font: glyph U+{v[0]:X4} is duplicated in the table");
            status = "already-patched"; detail = $"glyph U+{v[0]:X4} already exists in fnt_gui";
            break;
        }
        minY = Math.Min(minY, v[2]);
        added.Add(new UndertaleFont.Glyph()
        {
            Character = (ushort)v[0], SourceX = (ushort)v[1], SourceY = (ushort)v[2],
            SourceWidth = (ushort)v[3], SourceHeight = (ushort)v[4], Shift = (short)v[5], Offset = (short)v[6]
        });
    }
    if (status == "ok" && added.Count(g => g.Character >= 0xAC00 && g.Character <= 0xD7A3) != 11172)
        throw new ScriptException("10-font: table does not contain all 11172 Hangul syllables");
    if (status == "ok")
    {
        oldItem = font.Texture;
        atlas = new MagickImage(atlasPath);
        if (atlas.Width != 2048 || atlas.Height != 2048)
            throw new ScriptException("10-font: atlas must be 2048x2048");
        worker = new TextureWorker();
        var original = worker.GetTextureFor(oldItem, "fnt_gui", true);
        if (original.Height > minY || original.Width > atlas.Width)
        {
            status = "resource-missing"; detail = $"original fnt_gui region {original.Width}x{original.Height} overlaps added glyphs (first row y={minY})";
        }
        else if (!KoProbe())
        {
            atlas.Composite(original, 0, 0, CompositeOperator.Copy);
        }
    }
}
KoRecordGroup(GroupId, status, detail);
KoRequireBuildable(new[] { GroupId }, "10-font");

if (KoProbe() || status != "ok")
{
    Console.WriteLine($"10-font: {GroupId} {status}" + (KoProbe() ? " (probe, nothing changed)" : ""));
}
else
{
    int glyphsBefore = font.Glyphs.Count;
    var texture = new UndertaleEmbeddedTexture();
    texture.Name = new UndertaleString($"Texture {Data.EmbeddedTextures.Count}");
    texture.Scaled = oldItem.TexturePage.Scaled;
    texture.TextureData.Image = GMImage.FromMagickImage(atlas).ConvertToFormat(GMImage.ImageFormat.Bz2Qoi);
    texture.TextureWidth = (int)atlas.Width;
    texture.TextureHeight = (int)atlas.Height;
    Data.EmbeddedTextures.Add(texture);
    group.TexturePages.Add(new UndertaleResourceById<UndertaleEmbeddedTexture, UndertaleChunkTXTR>() { Resource = texture });

    ushort w = (ushort)atlas.Width, h = (ushort)atlas.Height;
    var item = new UndertaleTexturePageItem()
    {
        Name = new UndertaleString($"PageItem {Data.TexturePageItems.Count}"), TexturePage = texture,
        SourceX = 0, SourceY = 0, SourceWidth = w, SourceHeight = h,
        TargetX = 0, TargetY = 0, TargetWidth = w, TargetHeight = h, BoundingWidth = w, BoundingHeight = h
    };
    Data.TexturePageItems.Add(item);
    font.Texture = item;

    var all = font.Glyphs.Concat(added).OrderBy(g => g.Character).ToList();
    font.Glyphs.Clear();
    foreach (var glyph in all) font.Glyphs.Add(glyph);
    font.RangeEnd = all.Max(g => (uint)g.Character);
    KoSetStat("fontGlyphsBefore", glyphsBefore);
    KoSetStat("fontGlyphsAdded", added.Count);
    KoRecordApplied(new[] { GroupId });
    Console.WriteLine($"10-font: fnt_gui glyphs={font.Glyphs.Count} added={added.Count} rangeEnd={font.RangeEnd}");
}
