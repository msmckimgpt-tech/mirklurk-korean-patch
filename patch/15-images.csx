// Registers the Korean images. Adds one new texture page with:
//   spr_pop_miss_ko : new 26x16, 21-frame popup (the original spr_pop_miss is left untouched)
//   spr_flags frame 9 : the Korean flag, appended after the existing nine frames
// 20-korean-code.csx makes the game use them only for the Korean language / Korean menu entry,
// so this script must run before it (file name order).
using System;
using System.IO;
using System.Linq;
using ImageMagick;
using UndertaleModLib.Util;

EnsureDataLoaded();

const int FrameW = 26, FrameH = 16, FrameCount = 21, FlagSize = 24, PageW = 1024, PageH = 64;

string dir = Path.GetFullPath(Path.Combine(Path.GetDirectoryName(ScriptPath), "..", "assets", "images"));
string stripPath = Path.Combine(dir, "pop_miss_ko.png");
string flagPath = Path.Combine(dir, "flag_ko.png");
if (!File.Exists(stripPath) || !File.Exists(flagPath))
    throw new ScriptException("15-images: image assets not found in " + dir);

var pop = Data.Sprites.ByName("spr_pop_miss");
var flags = Data.Sprites.ByName("spr_flags");
if (pop == null || flags == null)
    throw new ScriptException("15-images: base sprites not found");
if (Data.Sprites.ByName("spr_pop_miss_ko") != null)
    throw new ScriptException("15-images: already patched");
if (pop.Textures.Count != FrameCount || flags.Textures.Count != 9 || flags.Width != FlagSize || flags.Height != FlagSize)
    throw new ScriptException("15-images: base sprites differ from the supported build");

var strip = new MagickImage(stripPath);
var flag = new MagickImage(flagPath);
if (strip.Width != FrameW * FrameCount || strip.Height != FrameH || flag.Width != FlagSize || flag.Height != FlagSize)
    throw new ScriptException("15-images: unexpected image size");

// Layout: popup strip on row 2, flag on row 24, both with a 2 px border.
const int StripX = 2, StripY = 2, FlagX = 2, FlagY = 24;
var page = new MagickImage(MagickColors.Transparent, PageW, PageH);
page.Composite(strip, StripX, StripY, CompositeOperator.Copy);
page.Composite(flag, FlagX, FlagY, CompositeOperator.Copy);

var oldPage = flags.Textures[0].Texture.TexturePage;
var texture = new UndertaleEmbeddedTexture();
texture.Name = new UndertaleString($"Texture {Data.EmbeddedTextures.Count}");
texture.Scaled = oldPage.Scaled;
texture.TextureData.Image = GMImage.FromMagickImage(page).ConvertToFormat(GMImage.ImageFormat.Bz2Qoi);
texture.TextureWidth = PageW;
texture.TextureHeight = PageH;
Data.EmbeddedTextures.Add(texture);

UndertaleTexturePageItem Item(int x, int y, int w, int h)
{
    var item = new UndertaleTexturePageItem()
    {
        Name = new UndertaleString($"PageItem {Data.TexturePageItems.Count}"), TexturePage = texture,
        SourceX = (ushort)x, SourceY = (ushort)y, SourceWidth = (ushort)w, SourceHeight = (ushort)h,
        TargetX = 0, TargetY = 0, TargetWidth = (ushort)w, TargetHeight = (ushort)h,
        BoundingWidth = (ushort)w, BoundingHeight = (ushort)h
    };
    Data.TexturePageItems.Add(item);
    return item;
}

var popKo = new UndertaleSprite()
{
    Name = Data.Strings.MakeString("spr_pop_miss_ko"),
    Width = FrameW, Height = FrameH,
    MarginLeft = 0, MarginRight = FrameW - 1, MarginTop = 0, MarginBottom = FrameH - 1,
    Transparent = pop.Transparent, Smooth = pop.Smooth, Preload = pop.Preload,
    BBoxMode = pop.BBoxMode, SepMasks = pop.SepMasks,
    OriginX = FrameW / 2, OriginY = pop.OriginY,
    IsSpecialType = pop.IsSpecialType, SVersion = pop.SVersion, SSpriteType = pop.SSpriteType,
    GMS2PlaybackSpeed = pop.GMS2PlaybackSpeed, GMS2PlaybackSpeedType = pop.GMS2PlaybackSpeedType
};
for (int i = 0; i < FrameCount; i++)
    popKo.Textures.Add(new UndertaleSprite.TextureEntry() { Texture = Item(StripX + i * FrameW, StripY, FrameW, FrameH) });
Data.Sprites.Add(popKo);
flags.Textures.Add(new UndertaleSprite.TextureEntry() { Texture = Item(FlagX, FlagY, FlagSize, FlagSize) });

// Register the page (and the new sprite) in every texture group that owns the base sprites.
var groups = Data.TextureGroupInfo.Where(g => g.Sprites.Any(r => r.Resource == flags || r.Resource == pop)).ToList();
if (groups.Count == 0)
    throw new ScriptException("15-images: texture group of the base sprites not found");
foreach (var g in groups)
{
    g.TexturePages.Add(new UndertaleResourceById<UndertaleEmbeddedTexture, UndertaleChunkTXTR>() { Resource = texture });
    if (g.Sprites.Any(r => r.Resource == pop))
        g.Sprites.Add(new UndertaleResourceById<UndertaleSprite, UndertaleChunkSPRT>() { Resource = popKo });
}
Console.WriteLine($"15-images: spr_pop_miss_ko frames={popKo.Textures.Count}, spr_flags frames={flags.Textures.Count}, groups={groups.Count}");
