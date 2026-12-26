@echo off
setlocal
rem Self-contained CMD/PowerShell hybrid. Windows 10/11 or Server 2016+.
set "OMP_INSTALL_SELF=%~f0"
set "OMP_INSTALL_REF=%~1"
if not "%~2"=="" (
    echo Usage: install-omp.bat [vVERSION]
    exit /b 1
)
set "OMP_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "OMP_PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%OMP_PS%" (
    echo Error: Windows PowerShell 5.1 is required. Use Windows 10/11 or Server 2016+.
    exit /b 1
)
"%OMP_PS%" -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "try { $text = [IO.File]::ReadAllText($env:OMP_INSTALL_SELF); & ([scriptblock]::Create(($text -split '(?m)^# POWERSHELL_PAYLOAD\r?$', 2)[1])); exit 0 } catch { [Console]::Error.WriteLine($_); exit 1 }"
exit /b %errorlevel%
# POWERSHELL_PAYLOAD
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
if ($PSVersionTable.PSVersion -lt [version]'5.1') { throw 'PowerShell 5.1 or newer is required.' }
if ($env:OMP_INSTALL_REF -and $env:OMP_INSTALL_REF -notmatch '^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$') {
    throw 'Expected a release tag such as v18.8.9.'
}
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$env:PI_BUILD_URL = 'https://build.stencil.so'
if (-not $env:PI_INSTALL_DIR) { $env:PI_INSTALL_DIR = Join-Path $env:LOCALAPPDATA 'omp' }
$installer = Join-Path ([IO.Path]::GetTempPath()) ('omp-bootstrap-' + [guid]::NewGuid().ToString('N') + '.ps1')
$log = Join-Path ([IO.Path]::GetTempPath()) ('omp-install-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + "-$PID.log")
$logging = $false
try {
    try {
        Start-Transcript -LiteralPath $log | Out-Null
        $logging = $true
        Write-Host "Installation log: $log"
    } catch { Write-Warning "Cannot start installation log: $_" }
    Write-Host 'Fetching official OMP installer...'
    Invoke-WebRequest -UseBasicParsing -Uri 'https://omp.sh/install.ps1' -OutFile $installer -TimeoutSec 120
    $parameters = @{ Binary = $true }
    if ($env:OMP_INSTALL_REF) { $parameters.Ref = $env:OMP_INSTALL_REF }
    # PS 5.1's web cmdlet otherwise depends on legacy Internet Explorer setup.
    $PSDefaultParameterValues['Invoke-WebRequest:UseBasicParsing'] = $true
    # Scope the download override to this installer invocation. Upstream still
    # selects the release, verifies the signature and hash, and moves the file.
    function Invoke-WebRequest {
        param($Uri, $OutFile, $TimeoutSec)
        $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
        if ($OutFile -ne (Join-Path $env:PI_INSTALL_DIR '.omp.download.exe') -or
            $args.Count -or -not (Test-Path -LiteralPath $curl -PathType Leaf)) {
            Write-Host 'Downloading with PowerShell...'
            $ProgressPreference = 'Continue'
            return Microsoft.PowerShell.Utility\Invoke-WebRequest @PSBoundParameters @args
        }

        for ($attempt = 1; $attempt -le 3; $attempt++) {
            Write-Host "curl.exe download attempt $attempt/3 (restart below 32 KiB/s for 45 seconds)"
            & $curl -q --fail --location --proto '=https' --globoff --progress-bar `
                --connect-timeout 30 --max-time $TimeoutSec --speed-limit 32768 --speed-time 45 `
                --output $OutFile --url $Uri
            $code = $LASTEXITCODE
            if ($code -eq 0) {
                Write-Host 'Download complete. Verifying SHA-256...'
                return
            }
            if ($attempt -eq 3 -or $code -notin 5,6,7,18,22,28,35,52,55,56,92) {
                throw "curl.exe download failed (exit $code, attempt $attempt)."
            }
            Write-Host "curl.exe exited with $code. Retrying in 3 seconds..."
            Start-Sleep -Seconds 3
        }
    }
    & $installer @parameters
    $binary = Join-Path $env:PI_INSTALL_DIR 'omp.exe'
    & $binary --version
    if ($LASTEXITCODE -ne 0) { throw "OMP startup check failed (exit $LASTEXITCODE)." }
    Write-Host "Official OMP installed: $binary"
    Write-Host 'Open a new terminal to use omp from PATH.'
    if ($env:OMP_HARNESS_MANAGER) {
        $itemId = if ($env:OMP_HARNESS_ITEM_ID) { $env:OMP_HARNESS_ITEM_ID } else { 'omp' }
        & $env:OMP_HARNESS_MANAGER state set $itemId true
        if ($LASTEXITCODE -ne 0) { throw 'Failed to record installation state.' }
    }
} catch {
    Write-Host "Installation failed: $_"
    throw
} finally {
    if ($logging) { Stop-Transcript -ErrorAction SilentlyContinue | Out-Null }
    Remove-Item -LiteralPath $installer -Force -ErrorAction SilentlyContinue
}
