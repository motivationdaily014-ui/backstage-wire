# Builds site/index.html from the feeds listed in sources.json.
# Runs on Windows PowerShell 5.1 and PowerShell 7 (GitHub Actions).
$ErrorActionPreference = 'Stop'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
$root = $PSScriptRoot
$UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36'
$MaxAgeDays = 45
$DefaultMax = 12
$now = [DateTimeOffset]::UtcNow

function Get-Text([string]$url) {
  $r = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 30 -UserAgent $UA -Headers @{ 'Accept' = 'application/rss+xml, application/atom+xml, application/xml, text/xml, text/html, */*' }
  $bytes = $r.RawContentStream.ToArray()
  $t = [Text.Encoding]::UTF8.GetString($bytes)
  return $t.TrimStart([char]0xFEFF, ' ', "`r", "`n", "`t")
}

function Clean([string]$s, [int]$max = 0) {
  if (-not $s) { return '' }
  $s = [regex]::Replace($s, '<(script|style)[\s\S]*?</\1>', ' ')
  $s = [regex]::Replace($s, '<[^>]+>', ' ')
  $s = [Net.WebUtility]::HtmlDecode($s)
  $s = [regex]::Replace($s, '\s+', ' ').Trim()
  if ($max -gt 0 -and $s.Length -gt $max) {
    $cut = $s.Substring(0, $max)
    $sp = $cut.LastIndexOf(' ')
    if ($sp -gt $max * 0.6) { $cut = $cut.Substring(0, $sp) }
    $s = $cut.TrimEnd(',', '.', ';', ':', ' ') + '...'
  }
  return $s
}

function Parse-Date([string]$s) {
  if (-not $s) { return $null }
  $s = $s.Trim()
  $s = [regex]::Replace($s, '^[A-Za-z]{3},\s*', '')
  $zones = @{ 'GMT' = '+00:00'; 'UTC' = '+00:00'; 'UT' = '+00:00'; 'Z' = '+00:00'; 'EST' = '-05:00'; 'EDT' = '-04:00'; 'CST' = '-06:00'; 'CDT' = '-05:00'; 'PST' = '-08:00'; 'PDT' = '-07:00' }
  foreach ($k in $zones.Keys) { if ($s -match " $k$") { $s = $s -replace " $k$", (' ' + $zones[$k]) } }
  $s = [regex]::Replace($s, ' ([+-]\d{2})(\d{2})$', ' $1:$2')
  $d = [DateTimeOffset]::MinValue
  $styles = [Globalization.DateTimeStyles]::AssumeUniversal
  if ([DateTimeOffset]::TryParse($s, [Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$d)) { return $d.ToUniversalTime() }
  return $null
}

function Child($node, [string[]]$names) {
  foreach ($n in $names) {
    foreach ($c in $node.ChildNodes) { if ($c.LocalName -eq $n) { return $c } }
  }
  return $null
}

function Read-Feed($src) {
  $xmlText = Get-Text $src.url
  if ($xmlText.StartsWith('{')) {
    # JSON from the rss2json fallback service
    $j = $xmlText | ConvertFrom-Json
    if ($j.status -ne 'ok') { throw "rss2json: $($j.message)" }
    $out = @()
    foreach ($it in $j.items) {
      $date = Parse-Date $it.pubDate
      if ($it.title -and $it.link -and $date) { $out += [pscustomobject]@{ title = (Clean $it.title); link = $it.link; date = $date; summary = (Clean $it.description 260); author = (Clean $it.author 60) } }
    }
    return $out
  }
  $settings = New-Object Xml.XmlReaderSettings
  $settings.DtdProcessing = [Xml.DtdProcessing]::Ignore
  $settings.XmlResolver = $null
  $reader = [Xml.XmlReader]::Create((New-Object IO.StringReader $xmlText), $settings)
  $doc = New-Object Xml.XmlDocument
  $doc.Load($reader)
  $out = @()
  foreach ($it in $doc.SelectNodes("//*[local-name()='item' or local-name()='entry']")) {
    $title = Clean (Child $it @('title')).InnerText
    $link = ''
    foreach ($c in $it.ChildNodes) {
      if ($c.LocalName -ne 'link') { continue }
      $href = $c.GetAttribute('href')
      $rel = $c.GetAttribute('rel')
      if ($href) { if (-not $rel -or $rel -eq 'alternate') { $link = $href; break } }
      elseif ($c.InnerText) { $link = $c.InnerText.Trim(); break }
    }
    if (-not $link) { $g = Child $it @('guid'); if ($g -and $g.InnerText -match '^https?://') { $link = $g.InnerText.Trim() } }
    $dn = Child $it @('pubDate', 'published', 'updated', 'date')
    $date = $null; if ($dn) { $date = Parse-Date $dn.InnerText }
    $sn = Child $it @('description', 'summary', 'encoded', 'content')
    $summary = ''; if ($sn) { $summary = Clean $sn.InnerText 260 }
    $an = Child $it @('creator', 'author')
    $author = ''; if ($an) { $author = Clean $an.InnerText 60 }
    if ($title -and $link -and $date) { $out += [pscustomobject]@{ title = $title; link = $link; date = $date; summary = $summary; author = $author } }
  }
  return $out
}

function Get-Meta([string]$html, [string]$prop) {
  $p = [regex]::Escape($prop)
  $m = [regex]::Match($html, "<meta[^>]+(?:property|name)=[""']$p[""'][^>]+content=[""']([^""']*)[""']")
  if (-not $m.Success) { $m = [regex]::Match($html, "<meta[^>]+content=[""']([^""']*)[""'][^>]+(?:property|name)=[""']$p[""']") }
  if ($m.Success) { return Clean $m.Groups[1].Value }
  return ''
}

# For newsletters with no RSS (some beehiiv sites): read post URLs from the sitemap,
# then the newest posts' own pages for title, description and date.
function Read-Sitemap($src, [int]$take) {
  # "match" picks which sitemap URLs are posts (default: beehiiv's /p/ pages).
  $pat = '/p/'; if ($src.match) { $pat = $src.match }
  # "also" lists extra sitemaps to merge in (e.g. several sections of one site).
  $maps = @($src.url); if ($src.also) { $maps += @($src.also) }
  $posts = @()
  foreach ($map in $maps) {
    $xml = Get-Text $map
    $idx = 0
    foreach ($m in [regex]::Matches($xml, '<url>\s*<loc>([^<]+)</loc>(?:\s*<lastmod>([^<]+)</lastmod>)?')) {
      $loc = $m.Groups[1].Value
      if ($loc -notmatch $pat) { continue }
      # Prefer a date written in the URL itself (/2026/12/08/), since some sitemaps stamp every page the same.
      $mod = $null
      $dm = [regex]::Match($loc, '/(\d{4})/(\d{2})/(\d{2})/')
      if ($dm.Success) { $mod = Parse-Date ("{0}-{1}-{2}T12:00:00Z" -f $dm.Groups[1].Value, $dm.Groups[2].Value, $dm.Groups[3].Value) }
      if (-not $mod) { $mod = Parse-Date $m.Groups[2].Value }
      # idx keeps the sitemap's own order (newest first on most sites) when there are no dates.
      $posts += [pscustomobject]@{ loc = $loc; mod = $mod; idx = $idx }
      $idx++
    }
  }
  $posts = $posts | Sort-Object -Property @{ Expression = { if ($_.mod) { $_.mod.UtcTicks } else { 0 } }; Descending = $true }, @{ Expression = { $_.idx }; Ascending = $true } | Select-Object -First ($take * 2 + 6)
  $out = @()
  foreach ($p in $posts) {
    try {
      $html = Get-Text $p.loc
      $title = Get-Meta $html 'og:title'
      if (-not $title) { $title = Get-Meta $html 'twitter:title' }
      if (-not $title) { $tm = [regex]::Match($html, '<title[^>]*>([^<]+)</title>'); if ($tm.Success) { $title = Clean $tm.Groups[1].Value } }
      if (-not $title) { continue }
      $date = Parse-Date (Get-Meta $html 'article:published_time')
      if (-not $date) {
        $dm = [regex]::Match($html, '"(?:datePublished|publish_date|published_at)"\s*:\s*"([^"]+)"')
        if ($dm.Success) { $date = Parse-Date $dm.Groups[1].Value }
      }
      if (-not $date) { $date = $p.mod }
      if (-not $date) { continue }
      $out += [pscustomobject]@{ title = $title; link = $p.loc; date = $date; summary = (Clean (Get-Meta $html 'og:description') 260); author = '' }
    } catch { Write-Host "    skip $($p.loc): $($_.Exception.Message)" }
  }
  return $out | Sort-Object -Property @{ Expression = { $_.date.UtcTicks } } -Descending | Select-Object -First $take
}

$sources = Get-Content -Raw -Encoding UTF8 (Join-Path $root 'sources.json') | ConvertFrom-Json
$items = New-Object System.Collections.ArrayList
$status = New-Object System.Collections.ArrayList
$seen = @{}

foreach ($src in $sources) {
  $max = $DefaultMax; if ($src.max) { $max = [int]$src.max }
  $row = [ordered]@{ name = $src.name; cat = $src.cat; site = $src.site; ok = $false; count = 0; latest = $null; note = ''; watch = [bool]$src.watch }
  if ($src.note) { $row.note = $src.note }
  # A source may list several candidate addresses in "urls"; each update tries them in order.
  $candidates = @(); if ($src.urls) { $candidates += @($src.urls) }; if ($src.url) { $candidates += $src.url }
  # Private feed addresses (like an email-to-RSS feed) live in a GitHub secret, not in this public file.
  if ($src.urlEnv) { $v = [Environment]::GetEnvironmentVariable($src.urlEnv); if ($v) { $candidates += $v.Trim(); $row.note = '' } }
  if (-not $candidates.Count) { Write-Host "-- $($src.name): no feed yet"; [void]$status.Add($row); continue }
  # Some sites (Substack especially) block cloud servers like GitHub's. As a last resort,
  # fetch the same feed through the free rss2json service.
  if ($src.type -ne 'sitemap') { $candidates += ('https://api.rss2json.com/v1/api.json?rss_url=' + [uri]::EscapeDataString($candidates[0])) }
  try {
    $got = $null; $lastErr = $null
    foreach ($cu in $candidates) {
      try {
        $one = [pscustomobject]@{ url = $cu; type = $src.type; match = $src.match; also = $src.also }
        if ($src.type -eq 'sitemap') { $raw = @(Read-Sitemap $one $max) } else { $raw = @(Read-Feed $one) }
        $recent = @($raw | Where-Object { ($now - $_.date).TotalDays -le $MaxAgeDays -and $_.date -le $now.AddHours(2) } |
          Sort-Object -Property @{ Expression = { $_.date.UtcTicks } } -Descending | Select-Object -First $max)
        if ($null -eq $got -or $recent.Count -gt $got.Count) { $got = $recent }
        if ($recent.Count) { break }
      } catch { $lastErr = $_ }
    }
    if ($null -eq $got) { throw $lastErr }
    foreach ($g in $got) {
      $key = ($g.link -replace '[?#].*$', '').TrimEnd('/')
      if ($seen.ContainsKey($key)) { continue }
      $seen[$key] = 1
      [void]$items.Add([ordered]@{
        s = $src.name; c = $src.cat; t = $g.title; u = $g.link; x = $g.summary; a = $g.author
        d = $g.date.ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture); p = [bool]$src.paid
      })
    }
    $row.ok = $true; $row.count = $got.Count
    if ($got.Count) { $row.latest = $got[0].date.ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture) }
    Write-Host ("OK {0}: {1} items" -f $src.name, $got.Count)
  } catch {
    $row.err = "$($_.Exception.Message)"
    if ($src.watch) { $row.note = 'Not working yet. Checked again on every update.' }
    else { $row.note = 'Could not load the feed on the last update.' }
    Write-Host ("!! {0}: {1}" -f $src.name, $_.Exception.Message)
  }
  [void]$status.Add($row)
}

$sorted = @($items | Sort-Object -Property @{ Expression = { $_.d } } -Descending)
$payload = [ordered]@{ built = $now.ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture); items = $sorted; sources = @($status) }
$json = ConvertTo-Json -InputObject $payload -Depth 5 -Compress

# Password lock: if SITE_PASSWORD is set (a GitHub secret), encrypt the stories so the page
# can only be read with the password. PBKDF2-SHA256 -> AES-256-CBC + HMAC-SHA256.
$pw = $env:SITE_PASSWORD
if ($pw) {
  $saltStr = 'backstage-wire-v1'; $iter = 150000
  $kdf = [Security.Cryptography.Rfc2898DeriveBytes]::new($pw, [Text.Encoding]::UTF8.GetBytes($saltStr), $iter, [Security.Cryptography.HashAlgorithmName]::SHA256)
  $k = $kdf.GetBytes(64)
  $aes = [Security.Cryptography.Aes]::Create()
  $aes.Mode = [Security.Cryptography.CipherMode]::CBC
  $aes.Padding = [Security.Cryptography.PaddingMode]::PKCS7
  $aes.Key = [byte[]]$k[0..31]
  $aes.GenerateIV()
  $iv = $aes.IV
  $plain = [Text.Encoding]::UTF8.GetBytes($json)
  $ct = $aes.CreateEncryptor().TransformFinalBlock($plain, 0, $plain.Length)
  $hmac = [Security.Cryptography.HMACSHA256]::new([byte[]]$k[32..63])
  $mac = $hmac.ComputeHash([byte[]]($iv + $ct))
  $json = ConvertTo-Json -Compress -InputObject ([ordered]@{ enc = 1; s = $saltStr; n = $iter; i = [Convert]::ToBase64String($iv); c = [Convert]::ToBase64String($ct); m = [Convert]::ToBase64String($mac) })
  Write-Host 'Password lock: on'
} else { Write-Host 'Password lock: off (no SITE_PASSWORD set)' }
$json = $json.Replace('<', '<').Replace('>', '>')

$template = [IO.File]::ReadAllText((Join-Path $root 'template.html'), [Text.Encoding]::UTF8)
$html = $template.Replace('/*__DATA__*/null', $json)
$outDir = Join-Path $root 'site'
if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Path $outDir | Out-Null }
[IO.File]::WriteAllText((Join-Path $outDir 'index.html'), $html, (New-Object Text.UTF8Encoding $false))
Write-Host ("Built site/index.html with {0} stories from {1} sources." -f $sorted.Count, ($status | Where-Object { $_.ok }).Count)
