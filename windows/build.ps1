# ChatAlert Windows 판 빌드·설치
#
#   powershell -ExecutionPolicy Bypass -File windows\build.ps1             빌드 → 설치 → 로그인 시 자동 실행 등록 → 시작
#   powershell -ExecutionPolicy Bypass -File windows\build.ps1 -NoStart    빌드·설치만
#   powershell -ExecutionPolicy Bypass -File windows\build.ps1 -Uninstall  끄고 지움(설정·로그는 남김)
#
# 설치 위치: %LOCALAPPDATA%\Programs\ChatAlert\ChatAlert.exe  (관리자 권한 필요 없음)
# 필요한 것: .NET 9 SDK (빌드), .NET 9 데스크톱 런타임 (실행)

param([switch]$NoStart, [switch]$Uninstall)
$ErrorActionPreference = 'Stop'

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$dest = Join-Path $env:LOCALAPPDATA 'Programs\ChatAlert'
$exe = Join-Path $dest 'ChatAlert.exe'
$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$shortcut = Join-Path ([Environment]::GetFolderPath('Programs')) 'ChatAlert.lnk'

# 실행 중인 ChatAlert 를 끈다 (실행 파일을 덮어쓰려면 꺼야 한다)
Get-Process ChatAlert -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Milliseconds 300

if ($Uninstall) {
    Remove-ItemProperty -Path $runKey -Name ChatAlert -ErrorAction SilentlyContinue
    Remove-Item $shortcut -ErrorAction SilentlyContinue
    Remove-Item $dest -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "ChatAlert 를 지웠습니다. 설정(~\.config\chat-alert)과 로그(%LOCALAPPDATA%\ChatAlert)는 남겨 두었습니다."
    exit 0
}

# 실행 파일 하나로 묶는다(.NET 데스크톱 런타임은 PC 에 깔린 것을 쓴다)
$out = Join-Path $here 'bin\publish'
dotnet publish (Join-Path $here 'ChatAlert.csproj') -c Release -r win-x64 --self-contained false `
    -p:PublishSingleFile=true -o $out -nologo -v q
if ($LASTEXITCODE -ne 0) { throw "빌드 실패" }

New-Item -ItemType Directory -Force $dest | Out-Null
Copy-Item (Join-Path $out 'ChatAlert.exe') $dest -Force
Copy-Item (Join-Path $out 'config.example.json') $dest -Force

# 로그인 시 자동 실행 (메뉴의 '로그인 시 자동 실행' 으로 끄고 켤 수 있다)
Set-ItemProperty -Path $runKey -Name ChatAlert -Value "`"$exe`""

# 시작 메뉴 바로 가기 (검색해서 다시 켤 수 있게)
$ws = New-Object -ComObject WScript.Shell
$lnk = $ws.CreateShortcut($shortcut)
$lnk.TargetPath = $exe
$lnk.WorkingDirectory = $dest
$lnk.Description = '메신저·메일 알림을 여러 모니터에 다시 보여 줌'
$lnk.Save()

Write-Host "설치: $exe"
if (-not $NoStart) {
    Start-Process $exe
    Write-Host "시작했습니다 — 작업 표시줄 오른쪽 아래(숨겨진 아이콘)의 종 아이콘이 ChatAlert 입니다."
}
