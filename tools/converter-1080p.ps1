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
  [string]$Destino       = "gdrive:TotoFlix/Séries/The Last of Us",
  [string]$Temp          = "D:\conv-tmp",
  [int]   $Limite        = 0,       # 0 = todos
  [int]   $Altura        = 1080,
  [switch]$Audio51,                # por padrao o audio sai em estereo
  [switch]$BaixarAntes              # baixa o arquivo inteiro em vez de ler pela rede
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

# Listar o encoder NAO significa que ele funciona: o ffmpeg lista h264_nvenc
# mesmo sem GPU NVIDIA, e so na hora da conversao aparece "Cannot load
# nvcuda.dll". Entao testamos codificando um quadro de verdade.
function EncoderFunciona($enc) {
  $null = & ffmpeg -hide_banner -loglevel error -f lavfi -i color=black:s=320x240:d=0.1 `
            -c:v $enc -f null - 2>&1
  return ($LASTEXITCODE -eq 0)
}

Write-Host "  testando encoders (um quadro cada)..."
$encoder = $null
foreach ($cand in @("h264_nvenc","h264_qsv","h264_amf","libx264")) {
  if (EncoderFunciona $cand) { $encoder = $cand; break }
  Write-Host ("    " + $cand + ": nao funciona aqui")
}
if (-not $encoder) {
  Write-Host "Nenhum encoder H.264 disponivel no ffmpeg desta maquina." -ForegroundColor Red
  exit 1
}
$naPlaca = ($encoder -ne "libx264")
Write-Host ("  encoder: " + $encoder + $(if ($naPlaca) { "  (placa)" } else { "  (CPU - bem mais lento)" }))

$temZscale = ((ffmpeg -hide_banner -filters  2>&1) -join "`n") -match "zscale"
Write-Host ("  zscale (HDR):  " + $(if ($temZscale) { "sim" } else { "nao - HDR sairia lavado; vai converter sem HDR" }))

New-Item -ItemType Directory -Force -Path $Temp | Out-Null

# Por padrao o ffmpeg le o arquivo direto do Drive, por um servidor HTTP local
# que o rclone levanta. Assim nao existe etapa de download: a conversao comeca
# na hora, nao ocupa 10 GB de disco, e uma queda de rede nao joga fora o que
# ja foi baixado. Use -BaixarAntes para voltar ao modo antigo.
$porta = 8085
$servidor = $null
if (-not $BaixarAntes) {
  Write-Host "`n== subindo o servidor local do rclone (porta $porta) =="
  $servidor = Start-Process -FilePath "rclone" -PassThru -WindowStyle Hidden -ArgumentList @(
    "serve","http","--addr","127.0.0.1:$porta","--read-only",
    "--drive-root-folder-id",$PastaOrigemId,"--log-level","ERROR","gdrive:")
  # O processo existir nao quer dizer que a porta ja aceita conexao. Sem
  # esperar de verdade, as primeiras leituras voltam vazias e o script toma
  # decisoes erradas sobre o arquivo.
  $pronto = $false
  for ($i = 0; $i -lt 30 -and -not $servidor.HasExited; $i++) {
    try {
      $c = New-Object Net.Sockets.TcpClient
      $c.Connect("127.0.0.1", $porta); $c.Close()
      $pronto = $true; break
    } catch { Start-Sleep -Milliseconds 700 }
  }
  if (-not $pronto) {
    Write-Host "  nao subiu; voltando para o modo de baixar antes" -ForegroundColor Yellow
    if (-not $servidor.HasExited) { $servidor.Kill() }
    $servidor = $null; $BaixarAntes = $true
  } else {
    Write-Host "  ok (pid $($servidor.Id))"
  }
}

# Filtros. O tonemap so entra em arquivo HDR: sem ele a imagem sai acinzentada.
$fSimples = "scale=-2:${Altura},format=yuv420p"
# A ordem importa muito: reduzir PRIMEIRO e mapear os tons depois faz o
# trabalho pesado em 1080p em vez de 4K - quatro vezes menos pixels na CPU,
# que e onde estava o gargalo. A diferenca visual e desprezivel.
$fTonemap = "scale=-2:${Altura},zscale=t=linear:npl=100,format=gbrpf32le," +
            "zscale=p=bt709,tonemap=hable:desat=0," +
            "zscale=t=bt709:m=bt709:r=tv,format=yuv420p"

# Taxa alvo explicita: no AMF o modo por QP ignora o teto de taxa e gerava
# 19 Mbps num 1080p - arquivo maior que o 4K de origem. 5 a 6 Mbps em H.264
# 1080p ja e bem mais do que suficiente.
$codecV = switch ($encoder) {
  "h264_nvenc" { @("-c:v","h264_nvenc","-preset","p5","-rc","vbr",
                   "-b:v","5M","-maxrate","8M","-bufsize","16M") }
  "h264_qsv"   { @("-c:v","h264_qsv","-b:v","5M","-maxrate","8M","-bufsize","16M") }
  "h264_amf"   { @("-c:v","h264_amf","-quality","balanced","-rc","vbr_peak",
                   "-b:v","5M","-maxrate","8M","-bufsize","16M") }
  default      { @("-c:v","libx264","-preset","veryfast","-crf","22",
                   "-maxrate","8M","-bufsize","16M") }
}
# Estereo por padrao: o Chromium da webOS nao decodifica AAC multicanal, e um
# arquivo com audio 5.1 e recusado inteiro, mesmo com o video perfeito.
$codecA = if ($Audio51) { @("-c:a","aac","-b:a","384k") }
          else          { @("-c:a","aac","-ac","2","-b:a","192k") }

Write-Host "`n== lendo a pasta de origem =="
# --files-only porque o lsf tambem lista pastas, e uma pasta vinha sendo
# tratada como arquivo. A selecao e feita aqui no PowerShell em vez de
# --include/--exclude, que o proprio rclone avisa ter ordem indefinida
# quando os dois aparecem juntos. O filtro de "1080p" evita que o script
# tente converter o resultado da propria conversao, ja que origem e
# destino sao a mesma pasta.
$arquivos = @(rclone lsf @rcQ --drive-root-folder-id $PastaOrigemId "gdrive:" --files-only |
              ForEach-Object { $_.Trim() } |
              Where-Object { $_ -match '\.(mp4|mkv)$' -and $_ -notmatch '1080p' } |
              Sort-Object)

# O que ja existe no destino, lido de uma vez so. Consultar arquivo por
# arquivo nao funciona: colchete e curinga no rclone, entao um nome com
# "[1080p]" nunca casa e tudo parece faltar.
$jaNoDestino = @(rclone lsf @rcQ $Destino --files-only |
                 ForEach-Object { $_.Trim() } | Where-Object { $_ })
if ($Limite -gt 0) { $arquivos = $arquivos | Select-Object -First $Limite }
Write-Host ("  " + $arquivos.Count + " arquivo(s) a processar")

$feitos = 0; $pulados = 0; $falhas = 0
foreach ($nome in $arquivos) {
  $base    = [IO.Path]::GetFileNameWithoutExtension($nome)
  $nomeOut = "$base 1080p.mp4"
  $saida   = Join-Path $Temp $nomeOut
  $entrada = Join-Path $Temp $nome

  if ($jaNoDestino -contains $nomeOut) { Write-Host "`n-- ja no destino, pulando: $base"; $pulados++; continue }

  # Se a conversao ja foi feita numa execucao anterior, so falta enviar.
  if ((Test-Path -LiteralPath $saida) -and ((Get-Item -LiteralPath $saida).Length -gt 10MB)) {
    Write-Host "`n=== ja convertido, enviando: $base"
    rclone copy @rcQ $saida $Destino --progress
    Remove-Item -LiteralPath $saida -Force
    if (Test-Path -LiteralPath $entrada) { Remove-Item -LiteralPath $entrada -Force }
    $feitos++; continue
  }

  if ($BaixarAntes) {
    Write-Host "`n=== baixando: $nome"
    rclone copy @rcQ --drive-root-folder-id $PastaOrigemId "gdrive:$nome" $Temp --progress
    if (-not (Test-Path -LiteralPath $entrada)) { Write-Host "!!! download falhou: $nome" -ForegroundColor Red; $falhas++; continue }
    $fonte = $entrada
  } else {
    if (Test-Path -LiteralPath $entrada) { $fonte = $entrada }    # sobra de uma execucao anterior
    else { $fonte = "http://127.0.0.1:$porta/" + [uri]::EscapeDataString($nome) }
    Write-Host "`n=== lendo pela rede: $nome"
  }

  # Decidir pelo conteudo, nao pelo nome: um arquivo ja convertido pode estar
  # na pasta com o nome do original, e converter de novo so perde qualidade.
  function Sonda($campo, $fluxo) {
    $v = (& ffprobe -v error -select_streams $fluxo -show_entries "stream=$campo" -of csv=p=0 $fonte)
    if ($v) { ($v -split "`n")[0].Trim() } else { "" }
  }
  $altura  = [int]((Sonda "height"   "v:0") -as [int])
  if ($altura -le 0) { Start-Sleep -Seconds 2; $altura = [int]((Sonda "height" "v:0") -as [int]) }
  $codecIn = Sonda "codec_name" "v:0"
  $canais  = [int]((Sonda "channels" "a:0") -as [int])

  if ($altura -gt 0 -and $altura -le $Altura -and $codecIn -eq "h264" -and $canais -gt 0 -and $canais -le 2) {
    Write-Host "`n-- ja esta em ${altura}p h264 estereo, pulando: $base"
    $pulados++
    if (Test-Path -LiteralPath $entrada) { Remove-Item -LiteralPath $entrada -Force }
    continue
  }

  $trc = Sonda "color_transfer" "v:0"
  $ehHdr = ($trc -eq "smpte2084" -or $trc -eq "arib-std-b67")
  $vf = if ($ehHdr -and $temZscale) { $fTonemap } else { $fSimples }
  Write-Host ("=== convertendo: $base   (HDR: " + $(if ($ehHdr) { "sim" } else { "nao" }) + ")")

  # reconexao: numa leitura de 1 hora pela rede, um soluco nao pode matar tudo
  $rede = if ($fonte -like "http*") { @("-reconnect","1","-reconnect_streamed","1",
                                        "-reconnect_delay_max","30") } else { @() }
  & ffmpeg -nostdin -v warning -stats -y @rede -i $fonte -map 0:v:0 -map 0:a:0 -vf $vf `
      @codecV @codecA -movflags +faststart $saida

  if (Test-Path -LiteralPath $saida) {
    # legenda em portugues, se houver embutida: o app le .srt ao lado do video
    $srt = Join-Path $Temp "$base [1080p].pt.srt"
    & ffmpeg -nostdin -v error -y @rede -i $fonte "-map" "0:s:m:language:por?" $srt 2>$null
    if ((Test-Path -LiteralPath $srt) -and (Get-Item -LiteralPath $srt).Length -gt 100) {
      rclone copy @rcQ $srt $Destino
      Remove-Item -LiteralPath $srt -Force
    } elseif (Test-Path -LiteralPath $srt) { Remove-Item -LiteralPath $srt -Force }

    Write-Host "=== enviando para o Drive"
    rclone copy @rcQ $saida $Destino --progress
    Remove-Item -LiteralPath $saida -Force
    if (Test-Path -LiteralPath $entrada) { Remove-Item -LiteralPath $entrada -Force }
    $feitos++
  } else {
    Write-Host "!!! conversao falhou: $base" -ForegroundColor Red
    Write-Host "    o arquivo baixado foi mantido em $entrada —" -ForegroundColor Yellow
    Write-Host "    rodar de novo nao vai baixar outra vez." -ForegroundColor Yellow
    $falhas++
  }
}

if ($servidor -and -not $servidor.HasExited) { Stop-Process -Id $servidor.Id -Force }
Write-Host "`n== fim: $feitos convertido(s), $pulados pulado(s), $falhas falha(s) =="
Write-Host "Abra o TotoFlix e toque em ⟳ para a biblioteca pegar os novos arquivos."
