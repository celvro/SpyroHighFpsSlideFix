<#
.SYNOPSIS
    Composes a neon trail from pictures of Spyro at several spots, shot by one still camera (docs/nexus-page/README.md).
.DESCRIPTION
    -Dir holds 1.png, 2.png ... shot without his shadow, the same views without him, 1-bg.png ..., and base.png, the last
    spot with his shadow. base.png stays as shot; each earlier copy is cut out by its difference from its -bg picture
    and tinted with its own colour. -Oldest is the first copy's opacity, rising to -Opacity.
.EXAMPLE
    .\tools\nexus\New-SlideTrail.ps1 -Dir build\gallery\captures\a -Out trail.png -Tint 0.8 -Glow 0.8
#>
param([Parameter(Mandatory)] [string] $Dir, [Parameter(Mandatory)] [string] $Out,
      [string[]] $Colors = @('#00E5FF', '#1CF28A', '#39FF14', '#A8F90A', '#FFF200', '#FF8F3A', '#FF2BD6', '#C21BFF'),
      [double] $Tint = 0.8, [double] $Glow = 0.8, [int] $GlowRadius = 26, [double] $Opacity = 1, [double] $Oldest = -1, [double] $Bright = 1)
$ErrorActionPreference = 'Stop'
Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System; using System.Drawing; using System.Drawing.Imaging; using System.Runtime.InteropServices;
public static class SlideTrail {
    static byte[] Read(string p, out int w, out int h) {
        using (var src = new Bitmap(p)) using (var b = new Bitmap(src.Width, src.Height, PixelFormat.Format32bppRgb)) {
            using (var g = Graphics.FromImage(b)) g.DrawImage(src, 0, 0, src.Width, src.Height);
            w = b.Width; h = b.Height;
            var d = b.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppRgb);
            var a = new byte[w * h * 4]; Marshal.Copy(d.Scan0, a, 0, a.Length); b.UnlockBits(d); return a;
        }
    }
    static float Step(float a, float b, float x) { x = Math.Max(0, Math.Min(1, (x - a) / (b - a))); return x * x * (3 - 2 * x); }
    static float[] Blur(float[] s, int w, int h, int r) {
        var t = new float[s.Length]; var o = new float[s.Length]; float n = 2 * r + 1;
        for (int y = 0; y < h; y++) { float sum = 0; for (int x = -r; x < w; x++) {
            if (x + r < w) sum += s[y * w + x + r]; if (x - r - 1 >= 0) sum -= s[y * w + x - r - 1]; if (x >= 0) t[y * w + x] = sum / n; } }
        for (int x = 0; x < w; x++) { float sum = 0; for (int y = -r; y < h; y++) {
            if (y + r < h) sum += t[(y + r) * w + x]; if (y - r - 1 >= 0) sum -= t[(y - r - 1) * w + x]; if (y >= 0) o[y * w + x] = sum / n; } }
        return o;
    }
    // 1 where he covers the background.
    static float[] Matte(byte[] a, byte[] b, int w, int h) {
        var m = new float[w * h];
        for (int i = 0; i < m.Length; i++) {
            float db = a[i*4]-b[i*4], dg = a[i*4+1]-b[i*4+1], dr = a[i*4+2]-b[i*4+2];
            m[i] = Step(9, 24, Math.Max(Math.Abs(db), Math.Max(Math.Abs(dg), Math.Abs(dr))));
        }
        // Closes small holes, drops specks.
        var s = Blur(m, w, h, 4); for (int i = 0; i < m.Length; i++) m[i] = Step(0.25f, 0.6f, s[i]);
        return m;
    }
    public static void Run(string[] shots, string[] plates, string basePicture, int[] colors, string outFile, double tint, double glow, int radius, double opacity, double oldest, double bright) {
        int w, h, last = shots.Length - 1; var img = Read(shots[last], out w, out h);
        var front = Matte(img, Read(plates[last], out w, out h), w, h); img = Read(basePicture, out w, out h);
        var o = new float[w * h * 3]; for (int i = 0; i < w * h; i++) for (int c = 0; c < 3; c++) o[i*3+c] = img[i*4+c] / 255f;
        for (int n = 0; n < last; n++) {
            float fade = (float)(last < 2 ? opacity : oldest + (opacity - oldest) * n / (last - 1));
            var a = Read(shots[n], out w, out h); var m = Matte(a, Read(plates[n], out w, out h), w, h);
            var g = Blur(Blur(m, w, h, radius), w, h, radius / 2);
            float[] col = { (colors[n] & 255) / 255f, ((colors[n] >> 8) & 255) / 255f, ((colors[n] >> 16) & 255) / 255f };
            for (int i = 0; i < w * h; i++) {
                float over = 1 - front[i]; if (over <= 0) continue;
                float lum = (0.11f*a[i*4] + 0.59f*a[i*4+1] + 0.30f*a[i*4+2]) / 255f, hi = Step(0.55f, 1f, lum);
                for (int c = 0; c < 3; c++) {
                    float v = o[i*3+c], ga = (float)glow * g[i] * (1 - m[i]) * over * col[c];
                    v = 1 - (1 - v) * (1 - Math.Min(1, ga));
                    float neon = Math.Min(1, (float)bright * (col[c] * (0.30f + 1.7f * lum) + 0.6f * hi));
                    float body = (float)tint * neon + (1 - (float)tint) * a[i*4+c] / 255f;
                    o[i*3+c] = v + (body - v) * m[i] * over * fade;
                }
            }
        }
        for (int i = 0; i < w * h; i++) for (int c = 0; c < 3; c++) img[i*4+c] = (byte)Math.Max(0, Math.Min(255, o[i*3+c] * 255f + 0.5f));
        using (var b = new Bitmap(w, h, PixelFormat.Format32bppRgb)) {
            var d = b.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.WriteOnly, PixelFormat.Format32bppRgb);
            Marshal.Copy(img, 0, d.Scan0, img.Length); b.UnlockBits(d); b.Save(outFile, ImageFormat.Png);
        }
    }
}
'@
$folder = (Resolve-Path $Dir).Path
$count = @(Get-ChildItem $folder -Filter *-bg.png).Count
$shots = @(1..$count | ForEach-Object { Join-Path $folder "$_.png" }); $plates = @(1..$count | ForEach-Object { Join-Path $folder "$_-bg.png" })
$rgb = [int[]] @($Colors | ForEach-Object { [Convert]::ToInt32($_.TrimStart('#'), 16) })
if ($rgb.Count -lt $count - 1) { throw "$($count - 1) colours needed, got $($rgb.Count)" }
[SlideTrail]::Run($shots, $plates, (Join-Path $folder 'base.png'), $rgb, $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Out), $Tint, $Glow, $GlowRadius, $Opacity, $(if ($Oldest -lt 0) { $Opacity } else { $Oldest }), $Bright)
