# Папка lang_en/ для английского языка (см. ios_lang_dir в ios_chapters.gml):
#   strings.json (меню) и chapterN/strings.json — пустые, chapter1/strings.json — оригинальный lang_en.json главы 1
param([string]$Src, [string]$Dest)
$utf8 = New-Object Text.UTF8Encoding($false)
New-Item -ItemType Directory "$Dest" -Force | Out-Null
[IO.File]::WriteAllText("$Dest\strings.json", "{}", $utf8)
foreach ($n in 1..5) {
    New-Item -ItemType Directory "$Dest\chapter$n" -Force | Out-Null
    $en = "$Src\chapter${n}_windows\lang\lang_en.json"
    if (Test-Path $en) { Copy-Item $en "$Dest\chapter$n\strings.json" -Force }
    else { [IO.File]::WriteAllText("$Dest\chapter$n\strings.json", "{}", $utf8) }
    [IO.File]::WriteAllText("$Dest\chapter$n\chapter_settings.json", "{}", $utf8)
}
