param(
  [Parameter(Mandatory = $true)][string]$MsvcRoot,
  [Parameter(Mandatory = $true)][string]$SdkRoot,
  [Parameter(Mandatory = $true)][string]$OutputDirectory,
  [string]$SdkVersion = '10.0.22621.0',
  [string]$OutputName = 'ik_kugou_worker.exe'
)

$ErrorActionPreference = 'Stop'
$compilerRoot = (Resolve-Path -LiteralPath $MsvcRoot).Path
$kitRoot = (Resolve-Path -LiteralPath $SdkRoot).Path
$compiler = Join-Path $compilerRoot 'bin\Hostx64\x64\cl.exe'
$kitIncludes = Join-Path $kitRoot ('Include\' + $SdkVersion)
$kitLibraries = Join-Path $kitRoot ('Lib\' + $SdkVersion)
if (-not (Test-Path -LiteralPath $kitLibraries)) {
  $kitLibraries = $kitRoot
}
if (-not (Test-Path -LiteralPath $compiler)) {
  throw '找不到 MSVC x64 编译器'
}

$destination = [IO.Path]::GetFullPath($OutputDirectory)
[IO.Directory]::CreateDirectory($destination) | Out-Null
$source = Join-Path $PSScriptRoot 'ik_kugou_worker.cpp'
if ([IO.Path]::GetFileName($OutputName) -ne $OutputName -or [IO.Path]::GetExtension($OutputName) -ne '.exe') {
  throw '音效 worker 输出名称必须是 EXE 文件名'
}
$binary = Join-Path $destination $OutputName
$object = Join-Path $destination ([IO.Path]::ChangeExtension($OutputName, '.obj'))
$oldInclude = $env:INCLUDE
$oldLib = $env:LIB
$oldPath = $env:PATH
try {
  $env:INCLUDE = (@(
      (Join-Path $compilerRoot 'include'),
      (Join-Path $kitIncludes 'ucrt'),
      (Join-Path $kitIncludes 'shared'),
      (Join-Path $kitIncludes 'um')
    ) -join ';')
  $env:LIB = (@(
      (Join-Path $compilerRoot 'lib\x64'),
      (Join-Path $kitLibraries 'um\x64'),
      (Join-Path $kitLibraries 'ucrt\x64')
    ) -join ';')
  $env:PATH = (Join-Path $compilerRoot 'bin\Hostx64\x64') + ';' + $oldPath
  & $compiler /nologo /utf-8 /std:c++17 /O2 /MT /EHsc /W4 $source "/Fe:$binary" "/Fo:$object" /link bcrypt.lib kernel32.lib /SUBSYSTEM:CONSOLE
  if ($LASTEXITCODE -ne 0) {
    throw ('Windows 音效 worker 构建失败，退出码 ' + $LASTEXITCODE)
  }
  Get-FileHash -LiteralPath $binary -Algorithm SHA256
} finally {
  $env:INCLUDE = $oldInclude
  $env:LIB = $oldLib
  $env:PATH = $oldPath
}
