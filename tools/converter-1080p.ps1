# TotoFlix — converte uma pasta do Drive para 1080p H.264 e devolve ao Drive.
#
# Para que serve: a TV LG (webOS 4.5, Chromium 68) recusa HEVC 4K em app web,
# mesmo dizendo que suporta. 1080p H.264 + AAC é o único combo que toca na TV,
# no iPhone e no Chrome. Este script baixa, converte e sobe, um arquivo por vez,
# para não encher o disco.
#
# Uso, no PowerShell do servidor:
#   .\converter-1080p.ps1 -Limite 1          # só o primeiro, para testar
#   .\converter-1080p.ps1                    # todos
#
# Dá para interromper e rodar de novo: o que já está no destino é pulado.

param(
  [string]$PastaOrigemId = "1W4T3hRY4i7sMicvShMXm6XPkzto3JLrq",
  [string]$Destino       = "gdrive:TotoFlix/Séries/The Last of Us/Temporada 1",
  [string]$Temp          = "D:\conv-tmp",
  [int]   $Limite        = 0,       # 0 = todos
  [int]   $Altura        = 1080,
  [switch]$AudioEstereo             # por padrão mantém 5.1
)

# NAO usar "Stop" aqui: o rclone escreve avisos (NOTICE) na saida de erro, e o
# PowerShell 5.1 transforma isso em NativeCommandError e aborta o script.
$ErrorActionPreference = "Continue"

# Silencia os avisos do rclone; erros de verdade continuam aparecendo.
$rcQ = @("--log-level","ERROR")

function Exigir($cmd, $dica) {
  if (-not (Get-Command $cmd -ErrorAction SilentlyContinue)) {
    Write-Host "FALTA: $cmd" -ForegroundColor Red
    Write-Host "  $dica" -ForegroundColor Yellow
    exit 1
  }
}

Write-Host "== conferindo o ambiente =="
Exigir "ffmpeg"  "winget install --id Gyan.FFmpeg --scope machine"
Exigir "ffprobe" "vem junto com o ffmpeg"
Exigir "rclone"  "winget install --id Rclone.Rclone --scope machine"

$remotos = (rclone listremotes --ask-password=false 2>&1) -join " "
if ($remotos -match "password") {
  Write-Host "A configuracao do rclone esta protegida por senha." -ForegroundColor Red
  Write-Host "  Apague e refaca:  Remove-Item \"$env:APPDATA\rclone\rclone.conf\" -Force" -ForegroundColor Yellow
  Write-Host "  Depois:           rclone config create gdrive drive scope=drive" -ForegroundColor Yellow
  exit 1
}
if ($remotos -notmatch "gdrive:") {
  Write-Host "FALTA: o remote 'gdrive' do rclone nao existe nesta maquina." -ForegroundColor Red
  Write-Host "  Rode:  rclone config" -ForegroundColor Yellow
  Write-Host "  n (new) -> nome: gdrive -> tipo: drive -> client_id e secret em branco" -ForegroundColor Yellow
  Write-Host "  -> scope 1 (full access) -> resto em branco -> y no auto config (abre o" -ForegroundColor Yellow
  Write-Host "  navegador para autorizar) -> n em shared drive -> y para confirmar -> q" -ForegroundColor Yellow
  exit 1
}

$temNvenc  = ((ffmpeg -hide_banner -encoders 2>&1) -join "`n") -match "h264_nvenc"
$temZscale = ((ffmpeg -hide_banner -filters  2>&1) -join "`n") -match "zscale"
Write-Host ("  NVENC (placa): " + $(if ($temNvenc) { "sim" } else { "nao - vai usar a CPU, bem mais lento" }))
Write-Host ("  zscale (HDR):  " + $(if ($temZscale) { "sim" } else { "nao - HDR sairia lavado; vai converter sem HDR" }))

New-Item -ItemType Directory -Force -Path $Temp | Out-Null

# Filtros. O tonemap so entra em arquivo HDR: sem ele a imagem sai acinzentada.
$fSimples = "scale=-2:${Altura},format=yuv420p"
$fTonemap = "zscale=t=linear:npl=100,format=gbrpf32le,zscale=p=bt709," +
            "tonemap=hable:desat=0,zscale=t=bt709:m=bt709:r=tv," +
            "scale=-2:${Altura},format=yuv420p"

$codecV = if ($temNvenc) { @("-c:v","h264_nvenc","-preset","p5","-rc","vbr","-cq","23",
                             "-b:v","0","-maxrate","12M","-bufsize","24M") }
          else           { @("-c:v","libx264","-preset","medium","-crf","21") }
$codecA = if ($AudioEstereo) { @("-c:a","aac","-ac","2","-b:a","192k") }
          else               { @("-c:a","aac","-b:a","384k") }

Write-Host "`n== lendo a pasta de origem =="
$arquivos = @(rclone lsf @rcQ --drive-root-folder-id $PastaOrigemId "gdrive:" --include "*.mp4" --include "*.mkv" |
              ForEach-Object { $_.Trim() } | Where-Object { $_ } | Sort-Object)
if ($Limite -gt 0) { $arquivos = $arquivos | Select-Object -First $Limite }
Write-Host ("  " + $arquivos.Count + " arquivo(s) a processar")

$feitos = 0; $pulados = 0; $falhas = 0
foreach ($nome in $arquivos) {
  $base    = [IO.Path]::GetFileNameWithoutExtension($nome)
  $nomeOut = "$base [1080p].mp4"
  $saida   = Join-Path $Temp $nomeOut
  $entrada = Join-Path $Temp $nome

  $existe = $null
  try { $existe = (rclone lsf @rcQ "$Destino/$nomeOut" 2>$null) } catch { $existe = $null }
  if ($existe) { Write-Host "`n-- ja no destino, pulando: $base"; $pulados++; continue }

  Write-Host "`n=== baixando: $nome"
  rclone copy @rcQ --drive-root-folder-id $PastaOrigemId "gdrive:$nome" $Temp --progress
  if (-not (Test-Path $entrada)) { Write-Host "!!! download falhou: $nome" -ForegroundColor Red; $falhas++; continue }

  $trc = (& ffprobe -v error -select_streams v:0 -show_entries stream=color_transfer -of csv=p=0 $entrada)
  $ehHdr = ($trc -eq "smpte2084" -or $trc -eq "arib-std-b67")
  $vf = if ($ehHdr -and $temZscale) { $fTonemap } else { $fSimples }
  Write-Host ("=== convertendo: $base   (HDR: " + $(if ($ehHdr) { "sim" } else { "nao" }) + ")")

  & ffmpeg -nostdin -v warning -stats -y -i $entrada -map 0:v:0 -map 0:a:0 -vf $vf `
      @codecV @codecA -movflags +faststart $saida

  if (Test-Path $saida) {
    # legenda em portugues, se houver embutida: o app le .srt ao lado do video
    $srt = Join-Path $Temp "$base [1080p].pt.srt"
    & ffmpeg -nostdin -v error -y -i $entrada "-map" "0:s:m:language:por?" $srt 2>$null
    if ((Test-Path $srt) -and (Get-Item $srt).Length -gt 100) {
      rclone copy @rcQ $srt $Destino
      Remove-Item $srt -Force
    } elseif (Test-Path $srt) { Remove-Item $srt -Force }

    Write-Host "=== enviando para o Drive"
    rclone copy @rcQ $saida $Destino --progress
    Remove-Item $entrada, $saida -Force
    $feitos++
  } else {
    Write-Host "!!! conversao falhou: $base" -ForegroundColor Red
    Remove-Item $entrada -Force -ErrorAction SilentlyContinue
    $falhas++
  }
}

Write-Host "`n== fim: $feitos convertido(s), $pulados pulado(s), $falhas falha(s) =="
Write-Host "Abra o TotoFlix e toque em ⟳ para a biblioteca pegar os novos arquivos."
