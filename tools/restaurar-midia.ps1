# TotoFlix - recupera a pasta D:\Midia depois da perda de 05/12.
#
# Baixar e rodar, nunca colar: a colagem pelo acesso remoto come os cifroes,
# e foi exatamente isso que transformou um laco de mover arquivos num unico
# destino fixo, com cada episodio sobrescrevendo o anterior.

$ErrorActionPreference = "Continue"
$mid = "D:\Midia"

Write-Host "`n== filme ==" -ForegroundColor Cyan
$quebrado = Join-Path $mid "Filmes\Street Fighter (2026)\Street Fighter (2026)(_.Extension)"
$certo    = Join-Path $mid "Filmes\Street Fighter (2026)\Street Fighter (2026).mkv"
if (Test-Path -LiteralPath $quebrado) {
  Rename-Item -LiteralPath $quebrado -NewName "Street Fighter (2026).mkv" -Force
  Write-Host "  nome corrigido" -ForegroundColor Green
} elseif (Test-Path -LiteralPath $certo) {
  Write-Host "  ja estava certo"
} else {
  Write-Host "  !!! nao encontrei o arquivo do filme" -ForegroundColor Red
}

Write-Host "`n== sobra da 3a temporada ==" -ForegroundColor Cyan
# Esse arquivo e o S03E08 com o nome quebrado. A copia boa vem do Drive logo
# abaixo, entao ele so atrapalharia.
$sobra = Join-Path $mid "Series\Dark\(p[1])"
if (Test-Path -LiteralPath $sobra) {
  Remove-Item -LiteralPath $sobra -Force
  Write-Host "  removido" -ForegroundColor Green
} else {
  Write-Host "  nada a remover"
}

Write-Host "`n== baixando a 3a temporada do Drive ==" -ForegroundColor Cyan
$s03 = Join-Path $mid "Series\Dark\Season 03"
New-Item -ItemType Directory -Force -Path $s03 | Out-Null
rclone copy "gdrive:" $s03 --drive-root-folder-id 1fq_xTJNrX2qOgTP2jkXUmSu9Zk7pn3xf --progress

Write-Host "`n== como ficou ==" -ForegroundColor Cyan
Get-ChildItem -LiteralPath $mid -Recurse -File |
  Select-Object @{n='Arquivo';e={$_.FullName.Replace($mid,'')}}, @{n='GB';e={[math]::Round($_.Length/1GB,2)}} |
  Format-Table -AutoSize

Write-Host "A 2a temporada nao tem copia em lugar nenhum: precisa baixar o torrent de novo."
Write-Host "Depois, no Jellyfin: Painel > Bibliotecas > Varrer todas as bibliotecas."
