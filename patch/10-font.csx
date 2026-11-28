// Adds Galmuri11 Hangul glyphs (OFL 1.1) to fnt_gui on a new 2048x2048 texture page.
// The original fnt_gui region is composited from the user's own data.win; the shipped
// atlas (assets/font/hangul.png) contains no game data. Map labels, which use fnt_debug,
// are redirected to fnt_gui by 20-korean-code.csx.
using System;
using System.IO;
using System.Linq;
using System.Collections.Generic;
using System.Globalization;
using UndertaleModLib.Util;
using ImageMagick;

EnsureDataLoaded();

string assetDir = Path.GetFullPath(Path.Combine(Path.GetDirectoryName(ScriptPath), "..", "assets", "font"));
string atlasPath = Path.Combine(assetDir, "hangul.png");
string tablePath = Path.Combine(assetDir, "hangul.tsv");
if (!File.Exists(atlasPath) || !File.Exists(tablePath))
    throw new ScriptException("10-font: font assets not found in " + assetDir);

var font = Data.Fonts.ByName("fnt_gui");
if (font == null)
    throw new ScriptException("10-font: fnt_gui not found");
if (font.Glyphs.Any(g => g.Character >= 0xAC00 && g.Character <= 0xD7A3))
    throw new ScriptException("10-font: already patched");
var group = Data.TextureGroupInfo.ByName("gui");
if (group == null)
    throw new ScriptException("10-font: texture group 'gui' not found");

// Parse and validate the glyph table before touching any data.
var existing = new HashSet<int>(font.Glyphs.Select(g => (int)g.Character));
var added = new List<UndertaleFont.Glyph>();
int minY = int.MaxValue;
foreach (var line in File.ReadAllLines(tablePath))
{
    if (line.Length == 0) continue;
    var v = line.Split('\t').Select(x => int.Parse(x, CultureInfo.InvariantCulture)).ToArray();
    if (v.Length != 7)
        throw new ScriptException("10-font: bad table row: " + line);
    if (!existing.Add(v[0]))
        throw new ScriptException($"10-font: glyph U+{v[0]:X4} already exists or is duplicated");
    minY = Math.Min(minY, v[2]);
    added.Add(new UndertaleFont.Glyph()
    {
        Character = (ushort)v[0], SourceX = (ushort)v[1], SourceY = (ushort)v[2],
        SourceWidth = (ushort)v[3], SourceHeight = (ushort)v[4], Shift = (short)v[5], Offset = (short)v[6]
    });
}
if (added.Count(g => g.Character >= 0xAC00 && g.Character <= 0xD7A3) != 11172)
    throw new ScriptException("10-font: table does not contain all 11172 Hangul syllables");

var oldItem = font.Texture;
var atlas = new MagickImage(atlasPath);
if (atlas.Width != 2048 || atlas.Height != 2048)
    throw new ScriptException("10-font: atlas must be 2048x2048");
var worker = new TextureWorker();
var original = worker.GetTextureFor(oldItem, "fnt_gui", true);
if (original.Height > minY || original.Width > atlas.Width)
    throw new ScriptException($"10-font: original fnt_gui region {original.Width}x{original.Height} overlaps added glyphs (first row y={minY})");
atlas.Composite(original, 0, 0, CompositeOperator.Copy);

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
Console.WriteLine($"10-font: fnt_gui glyphs={font.Glyphs.Count} added={added.Count} rangeEnd={font.RangeEnd}");
