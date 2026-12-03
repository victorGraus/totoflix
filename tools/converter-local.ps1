param(
  [Parameter(Mandatory=$true)][string]$Origem,    # pasta no disco (ex.: C:\Users\robot\Downloads\Dark ...)
  [Parameter(Mandatory=$true)][string]$Destino,   # pasta no Drive (ex.: gdrive:TotoFlix/Series/Dark/Temporada 2)
  [string]$Temp    = "C:\conv-tmp",
  [int]$Altura     = 1080,
  [string]$Idioma  = "por",                       # faixa de audio preferida
  [int]$MinutosMin = 10,                          # ignora videos mais curtos que isto
  [switch]$Audio51                                # por padrao o audio sai em estereo
)

# ---------------------------------------------------------------------------
# TotoFlix - conversao a partir do disco local.
#
# Diferenca para o converter-1080p.ps1, que le direto do Drive: aqui o arquivo
# ja esta no disco, entao nao existe limite de leitura do Google no caminho e a
# conversao comeca na hora. So o resultado sobe - 2 GB em vez de 10.
#
# O trabalho e decidido por arquivo, nao por pasta:
#   . video ja em H.264 ate 1080p  -> copia o video, nao reencoda (segundos)
#   . video em HEVC/4K             -> reencoda, com tonemap se for HDR
#   . audio                        -> sempre AAC estereo, porque o Chromium da
#                                     webOS nao decodifica AAC multicanal nem
#                                     AC-3/E-AC-3, e recusa o arquivo inteiro
#   . varias faixas de audio       -> escolhe a do idioma pedido (DUAL vem com
#                                     ingles na frente, que foi o que apareceu
#                                     no Totoro)
#   . legenda embutida em texto    -> sai como .srt ao lado, que o app le
#
# O original no disco nunca e apagado.
# ---------------------------------------------------------------------------

$ErrorActionPreference = "Continue"
$rcQ = @("--log-level","ERROR")

function Linha($txt, $cor = "Gray") { Write-Host $txt -ForegroundColor $cor }

Write-Host "`n== conferindo o ambiente ==" -ForegroundColor Cyan
foreach ($prog in @("ffmpeg","ffprobe","rclone")) {
  if (-not (Get-Command $prog -ErrorAction SilentlyContinue)) {
    Linha "!!! $prog nao esta no PATH" Red; exit 1
  }
}
if (-not (Test-Path -LiteralPath $Origem)) { Linha "!!! pasta nao encontrada: $Origem" Red; exit 1 }

# Listar um encoder nao quer dizer que ele funciona: a maquina pode ter a
# biblioteca e nao ter a placa. Testa encodando um quadro de verdade.
function EncoderFunciona($enc) {
  & ffmpeg -hide_banner -loglevel error -f lavfi -i color=black:s=320x240:d=0.1 `
           -c:v $enc -f null - 2>$null
  return ($LASTEXITCODE -eq 0)
}
Write-Host "  testando encoders (um quadro cada)..."
$encoder = "libx264"
foreach ($e in @("h264_nvenc","h264_qsv","h264_amf")) {
  if (EncoderFunciona $e) { $encoder = $e; break } else { Write-Host "    $e : nao funciona aqui" }
}
Linha ("  encoder: " + $encoder + $(if ($encoder -eq "libx264") { "  (CPU)" } else { "  (placa)" })) Green
$temZscale = ((ffmpeg -hide_banner -filters 2>&1) -join "`n") -match "zscale"
Write-Host ("  zscale (HDR):  " + $(if ($temZscale) { "sim" } else { "nao - HDR sairia lavado" }))

$fSimples = "scale=-2:${Altura}:force_original_aspect_ratio=decrease,format=yuv420p"
# A ordem importa: reduzir primeiro e mapear os tons depois faz o trabalho
# pesado em 1080p em vez de 4K - quatro vezes menos pixels no filtro, que e
# onde esta o gargalo.
$fTonemap = "scale=-2:${Altura},zscale=t=linear:npl=100,format=gbrpf32le," +
            "zscale=p=bt709,tonemap=hable:desat=0," +
            "zscale=t=bt709:m=bt709:r=tv,format=yuv420p"

# Taxa alvo explicita: no AMF o modo por QP ignora o teto e gerava 19 Mbps num
# 1080p, arquivo maior que o 4K de origem.
$codecV = switch ($encoder) {
  "h264_nvenc" { @("-c:v","h264_nvenc","-preset","p5","-rc","vbr","-b:v","5M","-maxrate","8M","-bufsize","16M") }
  "h264_qsv"   { @("-c:v","h264_qsv","-b:v","5M","-maxrate","8M","-bufsize","16M") }
  "h264_amf"   { @("-c:v","h264_amf","-quality","balanced","-rc","vbr_peak","-b:v","5M","-maxrate","8M","-bufsize","16M") }
  default      { @("-c:v","libx264","-preset","veryfast","-crf","22","-maxrate","8M","-bufsize","16M") }
}
$codecA = if ($Audio51) { @("-c:a","aac","-b:a","384k") } else { @("-c:a","aac","-ac","2","-b:a","192k") }

# A pasta de trabalho precisa existir e a unidade tambem: o servidor da sala
# tem D:, esta maquina nao, e o ffmpeg so reclama de "No such file" bem depois.
$unidade = [IO.Path]::GetPathRoot($Temp)
if ($unidade -and -not (Test-Path -LiteralPath $unidade)) {
  Linha "  unidade $unidade nao existe; usando C:\conv-tmp" Yellow
  $Temp = "C:\conv-tmp"
}
if (-not (Test-Path -LiteralPath $Temp)) { New-Item -ItemType Directory -Force -Path $Temp | Out-Null }
$Palco = Join-Path $Temp "_envio"      # pasta com um arquivo por vez, so para o upload

# rclone trata [ ] { } * ? como curinga no caminho, e um nome de lancamento tem
# disso de sobra. --files-from-raw le o nome literal, sem interpretar nada.
# Out-Host e o resultado em variavel de script, nao por return: tudo que uma
# funcao do PowerShell escreve vira valor de retorno, entao o --progress do
# rclone sumia da tela e o upload ficava mudo por minutos.
$script:envioOk = $false
function Enviar($pastaLocal, $nome, $destino) {
  $lista = Join-Path $Temp "_envio.txt"
  [IO.File]::WriteAllText($lista, $nome + "`n", (New-Object Text.UTF8Encoding $false))
  # Blocos de 8 MiB (o padrao) rendem mal contra o Drive. 64 MiB costuma
  # multiplicar a velocidade; o custo e memoria, 64 MiB por transferencia.
  rclone copy @rcQ $pastaLocal $destino --files-from-raw $lista `
    --drive-chunk-size 64M --transfers 1 --progress --stats 10s | Out-Host
  $script:envioOk = ($LASTEXITCODE -eq 0)
  Remove-Item -LiteralPath $lista -Force -ErrorAction SilentlyContinue
}

Write-Host "`n== lendo $Origem ==" -ForegroundColor Cyan
$arquivos = @(Get-ChildItem -LiteralPath $Origem -Recurse -File |
              Where-Object { $_.Extension -match '^\.(mp4|mkv|avi|mov|m4v|ts)$' } |
              Sort-Object FullName)
Linha ("  " + $arquivos.Count + " arquivo(s) de video")
if (-not $arquivos.Count) { exit 0 }

$jaNoDestino = @(rclone lsf @rcQ $Destino --files-only 2>$null |
                 ForEach-Object { $_.Trim() } | Where-Object { $_ })
if ($jaNoDestino.Count) { Linha ("  " + $jaNoDestino.Count + " ja no destino") }

$feitos = 0; $pulados = 0; $falhas = 0
foreach ($f in $arquivos) {
  $base    = [IO.Path]::GetFileNameWithoutExtension($f.Name)
  $nomeOut = "$base.mp4"

  if ($jaNoDestino -contains $nomeOut) { Linha "`n-- ja no destino, pulando: $base" DarkGray; $pulados++; continue }

  Write-Host "`n=== $base" -ForegroundColor Cyan

  $json = (& ffprobe -v error -print_format json -show_streams -show_format $f.FullName | Out-String)
  if (-not $json) { Linha "    !!! ffprobe nao leu o arquivo" Red; $falhas++; continue }
  try { $info = $json | ConvertFrom-Json } catch { Linha "    !!! ffprobe devolveu algo ilegivel" Red; $falhas++; continue }

  # Lancamento costuma trazer junto um video curto de propaganda do grupo.
  # Sem este piso ele sobe para o Drive e vira um titulo no app.
  $dur = 0.0
  if ($info.format -and $info.format.duration) { $dur = [double]$info.format.duration }
  if ($dur -gt 0 -and $dur -lt ($MinutosMin * 60)) {
    Linha ("    " + [math]::Round($dur/60,1) + " min - curto demais, ignorando (propaganda?)") DarkGray
    $pulados++; continue
  }

  $vs = @($info.streams | Where-Object { $_.codec_type -eq "video" -and $_.disposition.attached_pic -ne 1 })
  $as = @($info.streams | Where-Object { $_.codec_type -eq "audio" })
  $ss = @($info.streams | Where-Object { $_.codec_type -eq "subtitle" })
  if (-not $vs.Count) { Linha "    !!! sem faixa de video" Red; $falhas++; continue }

  $v = $vs[0]
  $alt = [int]$v.height
  $hdr = ($v.color_transfer -eq "smpte2084" -or $v.color_transfer -eq "arib-std-b67")

  # Audio: prefere o idioma pedido. Em lancamento DUAL o ingles costuma vir
  # primeiro, e o <video> toca sempre a primeira faixa.
  $aEscolhida = $null
  foreach ($a in $as) {
    $lg = ""
    if ($a.tags -and $a.tags.language) { $lg = $a.tags.language.ToLower() }
    if ($lg -eq $Idioma -or $lg -eq "pt" -or $lg -eq "pt-br" -or $lg -eq "bra") { $aEscolhida = $a; break }
  }
  if (-not $aEscolhida -and $as.Count) { $aEscolhida = $as[0] }

  $copiarVideo = ($v.codec_name -eq "h264" -and $alt -gt 0 -and $alt -le $Altura)
  $copiarAudio = ($aEscolhida -and $aEscolhida.codec_name -eq "aac" -and [int]$aEscolhida.channels -le 2)

  $idiomaA = "?"
  if ($aEscolhida -and $aEscolhida.tags -and $aEscolhida.tags.language) { $idiomaA = $aEscolhida.tags.language }
  Write-Host ("    video: " + $v.codec_name + " " + $alt + "p" + $(if ($hdr) { " HDR" } else { "" }) +
              "  ->  " + $(if ($copiarVideo) { "copiar" } else { "reencodar" }))
  Write-Host ("    audio: " + $(if ($aEscolhida) { $aEscolhida.codec_name + " " + $aEscolhida.channels + "ch [" + $idiomaA + "]" } else { "nenhum" }) +
              "  ->  " + $(if ($copiarAudio) { "copiar" } else { "aac estereo" }) +
              $(if ($as.Count -gt 1) { "   (de " + $as.Count + " faixas)" } else { "" }))

  # Nada a mudar e ja em mp4: sobe o proprio arquivo, sem passar pelo ffmpeg.
  if ($copiarVideo -and $copiarAudio -and $as.Count -le 1 -and $f.Extension -ieq ".mp4") {
    Linha "    nada a converter - enviando o arquivo como esta" Green
    Enviar $f.DirectoryName $f.Name $Destino
    if ($script:envioOk) { $feitos++ } else { Linha "    !!! upload falhou" Red; $falhas++ }
    continue
  }

  Remove-Item -LiteralPath $Palco -Recurse -Force -ErrorAction SilentlyContinue
  New-Item -ItemType Directory -Force -Path $Palco | Out-Null
  $saida = Join-Path $Palco $nomeOut

  # Os parenteses em volta da concatenacao nao sao decorativos: dentro de um
  # array a virgula tem precedencia maior que o +, entao @("-map", "0:" + $i)
  # vira ("-map","0:") + $i -- tres elementos, e o indice sobra solto no fim
  # da linha de comando, onde o ffmpeg o toma como nome do arquivo de saida.
  $mapas = @("-map", ("0:" + $v.index))
  if ($aEscolhida) { $mapas += @("-map", ("0:" + $aEscolhida.index)) }
  $parteV = if ($copiarVideo) { @("-c:v","copy") }
            else { $vf = if ($hdr -and $temZscale) { $fTonemap } else { $fSimples }; @("-vf",$vf) + $codecV }
  $parteA = if ($copiarAudio) { @("-c:a","copy") } else { $codecA }

  if ([string]::IsNullOrWhiteSpace($saida) -or -not [IO.Path]::IsPathRooted($saida)) {
    Linha "    !!! caminho de saida invalido: '$saida'" Red
    Linha "        Temp='$Temp'  Palco='$Palco'  nomeOut='$nomeOut'" Red
    $falhas++; continue
  }

  # Uma lista so, montada de uma vez. Espalhar os argumentos em varias
  # variaveis com @ e quebrar a linha com crase ja custou uma execucao em que
  # o ffmpeg recebeu "0" como nome do arquivo de saida.
  $cmd = @("-nostdin","-v","warning","-stats","-y","-i",$f.FullName) +
         $mapas + $parteV + $parteA +
         @("-movflags","+faststart",$saida)
  Write-Host ("    ffmpeg " + ($cmd -join " ")) -ForegroundColor DarkGray

  $t0 = Get-Date
  & ffmpeg @cmd

  if (-not (Test-Path -LiteralPath $saida)) { Linha "    !!! conversao falhou" Red; $falhas++; continue }
  $mins = [math]::Round(((Get-Date) - $t0).TotalMinutes, 1)
  $gb   = [math]::Round((Get-Item -LiteralPath $saida).Length / 1GB, 2)
  Linha ("    pronto em $mins min - $gb GB") Green

  # Legenda em texto do idioma pedido. Legenda de imagem (PGS, VobSub) nao vira
  # .srt, entao e ignorada.
  $legs = @($ss | Where-Object {
    $_.codec_name -match '^(subrip|ass|ssa|mov_text|webvtt)$' -and
    $_.tags -and $_.tags.language -and
    ($_.tags.language.ToLower() -eq $Idioma -or $_.tags.language.ToLower() -like "pt*")
  })
  # Muito lancamento traz duas legendas em portugues: a "forced", que so
  # traduz as falas em outro idioma, e a completa. Pegar a primeira da lista
  # costuma pegar a forced, que na pratica parece uma legenda quebrada.
  $leg = $legs | Where-Object { -not ($_.disposition -and $_.disposition.forced -eq 1) } | Select-Object -First 1
  if (-not $leg) { $leg = $legs | Select-Object -First 1 }
  if ($leg) {
    $srt = Join-Path $Palco "$base.pt.srt"
    & ffmpeg -nostdin -v error -y -i $f.FullName -map ("0:" + $leg.index) $srt 2>$null
    if ((Test-Path -LiteralPath $srt) -and (Get-Item -LiteralPath $srt).Length -gt 100) {
      Linha "    legenda em portugues extraida" Green
    } elseif (Test-Path -LiteralPath $srt) { Remove-Item -LiteralPath $srt -Force }
  }

  Write-Host "    enviando para o Drive"
  $tudoOk = $true
  foreach ($x in (Get-ChildItem -LiteralPath $Palco -File)) {
    Enviar $Palco $x.Name $Destino
    if (-not $script:envioOk) { $tudoOk = $false }
  }
  if ($tudoOk) { $feitos++ } else { Linha "    !!! upload falhou" Red; $falhas++ }
  Remove-Item -LiteralPath $Palco -Recurse -Force -ErrorAction SilentlyContinue
}

Remove-Item -LiteralPath $Palco -Recurse -Force -ErrorAction SilentlyContinue
Write-Host "`n== fim: $feitos enviado(s), $pulados pulado(s), $falhas falha(s) ==" -ForegroundColor Cyan
Write-Host "Abra o TotoFlix e toque no botao de atualizar para a biblioteca pegar os novos arquivos."
Write-Host "Os arquivos originais continuam em $Origem."
