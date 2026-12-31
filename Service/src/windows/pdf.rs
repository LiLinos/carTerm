//! Pages of a PDF as pictures, drawn by Windows itself (`Windows.Data.Pdf`, technical-design.md
//! §23.13): by a script, because PowerShell can use that with nothing else installed. `pdf.rs` is
//! this for Linux.
use crate::procs;
use crate::sys::base64;
use std::env;
use std::path::Path;
use std::process::Command;
use std::time::Duration;

/// The sizes in one line, and behind that the JPEG.
const DRAWS: &str = r#"
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$null = [Windows.Data.Pdf.PdfDocument, Windows.Data.Pdf, ContentType = WindowsRuntime]
$null = [Windows.Storage.Streams.InMemoryRandomAccessStream, Windows.Storage.Streams, ContentType = WindowsRuntime]
$null = [Windows.Graphics.Imaging.BitmapEncoder, Windows.Graphics.Imaging, ContentType = WindowsRuntime]
$as = [WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 }
function Of($name) { @($as | Where-Object { $_.GetParameters()[0].ParameterType.Name -eq $name })[0] }
$from = [IO.WindowsRuntimeStreamExtensions]::AsRandomAccessStream([IO.File]::Open($env:CARTERM_FILE, 'Open', 'Read', 'ReadWrite'))
$d = (Of 'IAsyncOperation`1').MakeGenericMethod([Windows.Data.Pdf.PdfDocument]).Invoke($null, @([Windows.Data.Pdf.PdfDocument]::LoadFromStreamAsync($from))).Result
$n = [int]$env:CARTERM_PAGE - 1
$all = if ($n) { @($n) } else { 0..([Math]::Min($d.PageCount, 2000) - 1) }
$sizes = ($all | ForEach-Object { $s = $d.GetPage($_).Size; "$([Math]::Max(1, [int]$s.Width))x$([Math]::Max(1, [int]$s.Height))" }) -join ' '
$p = $d.GetPage($n)
$o = New-Object Windows.Data.Pdf.PdfPageRenderOptions
$o.DestinationWidth = [uint32][Math]::Max(1, $p.Size.Width * [Math]::Min(1800 / $p.Size.Width, 3600 / $p.Size.Height))
$o.BitmapEncoderId = [Windows.Graphics.Imaging.BitmapEncoder]::JpegEncoderId
$to = New-Object Windows.Storage.Streams.InMemoryRandomAccessStream
(Of 'IAsyncAction').Invoke($null, @($p.RenderToStreamAsync($to, $o))).Wait()
$out = [Console]::OpenStandardOutput()
$b = [Text.Encoding]::ASCII.GetBytes("$sizes`n"); $out.Write($b, 0, $b.Length)
[IO.WindowsRuntimeStreamExtensions]::AsStreamForRead($to.GetInputStreamAt(0)).CopyTo($out)
$out.Flush()
"#;

pub fn can() -> bool {
    true
}

/// How large each page is, and that one as JPEG; of a later one its own size only.
pub fn page(file: &Path, n: i64) -> Option<(Vec<[i64; 2]>, Vec<u8>)> {
    let script: Vec<u8> = DRAWS.encode_utf16().flat_map(u16::to_le_bytes).collect();
    // The newer PowerShell cannot do that.
    let mut c = Command::new(Path::new(&env::var_os("SystemRoot")?).join(r"System32\WindowsPowerShell\v1.0\powershell.exe"));
    c.args(["-NoProfile", "-NonInteractive", "-EncodedCommand", &base64(&script)]).env("CARTERM_FILE", file).env("CARTERM_PAGE", n.clamp(1, 1 << 20).to_string());
    let mut b = procs::output(&mut c, Duration::from_secs(20))?;
    let picture = b.split_off(b.iter().position(|b| *b == b'\n')? + 1);
    let size = |s: &str| s.split_once('x').and_then(|(w, h)| Some([w.parse().ok()?, h.parse().ok()?]));
    let sizes = String::from_utf8_lossy(&b).split_whitespace().map(size).collect::<Option<Vec<_>>>()?;
    picture.starts_with(b"\xff\xd8\xff").then_some((sizes, picture))
}

#[cfg(test)]
mod tests {
    #[test]
    fn windows_draws_it() {
        let (mut s, mut at) = ("%PDF-1.4\n".to_string(), vec![]);
        for (i, o) in ["/Type/Catalog/Pages 2 0 R", "/Type/Pages/Kids[3 0 R 4 0 R]/Count 2", "/Type/Page/Parent 2 0 R/MediaBox[0 0 300 600]", "/Type/Page/Parent 2 0 R/MediaBox[0 0 300 600]/Rotate 90"].iter().enumerate() {
            at.push(s.len());
            s += &format!("{} 0 obj<<{o}>>endobj\n", i + 1);
        }
        let from = s.len();
        s += &format!("xref\n0 5\n0000000000 65535 f \n{}trailer<</Size 5/Root 1 0 R>>\nstartxref\n{from}\n%%EOF\n", at.iter().map(|a| format!("{a:010} 00000 n \n")).collect::<String>());
        let f = std::env::temp_dir().join(format!("carterm 说明-{}.pdf", std::process::id()));
        std::fs::write(&f, s).unwrap();
        let (sizes, b) = super::page(&f, 1).unwrap();
        assert!(sizes.len() == 2 && sizes[0][1] == 2 * sizes[0][0] && sizes[1] == [sizes[0][1], sizes[0][0]] && b.len() > 1000, "{sizes:?} {}", b.len());
        assert_eq!(super::page(&f, 2).unwrap().0, sizes[1..]);
        assert!(super::page(&f, 3).is_none());
        std::fs::remove_file(&f).unwrap();
    }
}
