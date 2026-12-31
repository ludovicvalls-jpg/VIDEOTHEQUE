# Petit serveur local pour tester le site (http://localhost:8765), sans rien installer.
# Sert les fichiers du dossier du projet. Lancé par .claude/launch.json.
$racine = Split-Path -Parent $PSScriptRoot
$ecoute = New-Object System.Net.HttpListener
$ecoute.Prefixes.Add('http://localhost:8765/')
$ecoute.Start()
Write-Output "Serveur local : http://localhost:8765/ ($racine)"
$types = @{ '.html'='text/html; charset=utf-8'; '.js'='text/javascript; charset=utf-8'; '.css'='text/css; charset=utf-8';
  '.json'='application/json'; '.webmanifest'='application/manifest+json'; '.png'='image/png'; '.jpg'='image/jpeg';
  '.jpeg'='image/jpeg'; '.svg'='image/svg+xml'; '.ico'='image/x-icon' }
while ($ecoute.IsListening) {
  $ctx = $ecoute.GetContext()
  try {
    $chemin = [Uri]::UnescapeDataString($ctx.Request.Url.AbsolutePath).TrimStart('/')
    # Même relais que api/seances.js (Vercel), sans la mémoire, pour « Mon cinéma » (MesSeances.fr)
    $distant = $null
    if ($chemin -eq 'seances-api/cities') { $distant = 'https://messeances.fr/api/v1/cities' }
    elseif ($chemin -match '^seances-api/cinema/([\w.-]+)$') { $distant = 'https://messeances.fr/api/v1/theaters/' + $Matches[1] + '/showtimes' + $ctx.Request.Url.Query }
    if ($distant) {
      try {
        $client = New-Object System.Net.WebClient
        $client.Headers.Add("User-Agent", "MaVideotheque/1.0 (+https://www.mavideotheque.fr)")
        $octets = $client.DownloadData($distant)
        $ctx.Response.ContentType = 'application/json'
        $ctx.Response.OutputStream.Write($octets, 0, $octets.Length)
      } catch [System.Net.WebException] {
        $ctx.Response.StatusCode = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 502 }
      }
      continue
    }
    if ($chemin -eq '') { $chemin = 'index.html' }
    if ($chemin -match '^wantlist/[^/]+$') { $chemin = 'wantlist.html' } # même réécriture que vercel.json
    $fichier = [IO.Path]::GetFullPath((Join-Path $racine $chemin))
    if ($fichier.StartsWith($racine) -and (Test-Path $fichier -PathType Leaf)) {
      $octets = [IO.File]::ReadAllBytes($fichier)
      $type = $types[[IO.Path]::GetExtension($fichier).ToLower()]
      if (-not $type) { $type = 'application/octet-stream' }
      $ctx.Response.ContentType = $type
      $ctx.Response.Headers.Add('Cache-Control', 'no-store')
      $ctx.Response.OutputStream.Write($octets, 0, $octets.Length)
    } else {
      $ctx.Response.StatusCode = 404
    }
  } catch {
    $ctx.Response.StatusCode = 500
  } finally {
    $ctx.Response.Close()
  }
}
