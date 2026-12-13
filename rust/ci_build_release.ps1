# ------------------------------------------------------------------
# GitHub Actions(윈도우) 에서 MoAISearch 설치 파일 만들기
# => 개발 PC 의 Python 배포본(dist\simplerag) 없이, 지난 판 설치 파일에 든 런타임 · 모델을 그대로 재사용해
#    새 exe 두 개 + 새 문서 파서 DLL 로 바꿔 끼운 dist-rust 를 만들고 설치 파일로 묶는다.
#    1) 지난 판 설치 파일(MoAI-S 릴리스)을 조용히 설치 → 런타임 DLL · 모델 · 라이선스 · config.yaml 원본으로 쓴다
#    2) 문서 파서 DLL 저장소(SDP_ROOT)를 MSVC 로 빌드 — 개발 PC 와 같은 방식(Releases zip 은 MinGW 빌드라 쓰지 않는다)
#    3) SimpleRAG 시험(cargo test) · 빌드(cargo build --release)
#    4) dist-rust 조립 — 지난 판 파일 위에 새 exe · DLL · 설명서 · 기본 사전을 덮는다
#    5) 연기 시험 — 시험 문서를 색인하고 검색 · 질문(답변 생성)까지 해 본다
#    6) 설치 파일 만들기(build_installer.ps1) → 새 설치 파일을 조용히 설치해 다시 확인
#
# - 실행 : .github/workflows/windows-release.yml 이 부른다
#          powershell -ExecutionPolicy Bypass -File rust\ci_build_release.ps1 -BaseTag v0.1.7
# - 환경변수 : SDP_ROOT = 문서 파서 DLL 저장소 위치(기본: SimpleRAG 와 같은 상위 폴더의 Struct-DocParse-OCR-rust)
#              GH_TOKEN = 지난 판 설치 파일 받기(gh release download)
# - 주의 : 라이선스 문서(LICENSES_*.txt)는 지난 판 것을 그대로 쓴다 — 원문 폴더 licenses\ 가 저장소에 없어 새로 만들 수 없다
# ------------------------------------------------------------------
param(
    [string]$BaseTag = "v0.1.7",              # 런타임 · 모델을 가져올 지난 판 릴리스 태그
    [string]$BaseRepo = "kobongsoo/MoAI-S"    # 그 설치 파일이 올라간 저장소
)
$ErrorActionPreference = "Stop"

#----------------------------------------------------------------------
# 전역 변수들 선언
#----------------------------------------------------------------------
$rust = $PSScriptRoot                                   # SimpleRAG\rust
$root = Split-Path $rust -Parent                        # SimpleRAG
$dist = Join-Path $root "dist-rust"                     # 조립할 배포 폴더
$work = Join-Path $env:RUNNER_TEMP "moai-build"         # 받은 파일 · 설치본 · 시험 폴더
$baseDir = Join-Path $work "base"                       # 지난 판을 설치할 곳
$sdpRoot = $env:SDP_ROOT                                # 문서 파서 저장소
if (-not $sdpRoot) {
    $sdpRoot = Join-Path (Split-Path $root -Parent) "Struct-DocParse-OCR-rust"
}
New-Item -ItemType Directory -Force $work | Out-Null

#------------------------------------------------------------------
# 단계 제목 찍기 — 로그에서 단계를 쉽게 찾게
# -in : title = '1) 지난 판 설치'
#------------------------------------------------------------------
function Step($title) {
    ""
    "=" * 80
    "* $title"
    "=" * 80
}

#------------------------------------------------------------------
# 외부 명령 실행 후 종료 코드 검사 — 0 이 아니면 멈춘다
# -in : what = 실패할 때 보여 줄 이름 / block = 실행할 명령
#------------------------------------------------------------------
function Run($what, [scriptblock]$block) {
    & $block
    if ($LASTEXITCODE -ne 0) { throw "[error]$what 실패 (종료 코드 $LASTEXITCODE)" }
}

#==============================================================
# 1) 지난 판 설치 파일 받아 조용히 설치 — 런타임 · 모델 원본
#==============================================================
Step "1) 지난 판 $BaseTag 설치 파일 받기 · 설치"
$baseVer = $BaseTag.TrimStart("v")                                  # v0.1.7 → 0.1.7
$baseSetup = Join-Path $work "MoAISearch_Setup_$baseVer.exe"
if (-not (Test-Path $baseSetup)) {
    Run "지난 판 받기" { gh release download $BaseTag -R $BaseRepo -p "MoAISearch_Setup_$baseVer.exe" -D $work }
}
# /VERYSILENT = 창 없이, /TASKS="" = 바탕 화면 · 자동 시작 안 함, 설치 뒤 실행은 skipifsilent 라 뜨지 않는다
$p = Start-Process $baseSetup -ArgumentList "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/TASKS=`"`"", "/DIR=`"$baseDir`"" -Wait -PassThru
if ($p.ExitCode -ne 0) { throw "[error]지난 판 설치 실패 (종료 코드 $($p.ExitCode))" }
Get-ChildItem $baseDir | Select-Object Name, Length | Format-Table -AutoSize | Out-String

#==============================================================
# 2) 문서 파서 DLL 빌드 (MSVC)
#==============================================================
Step "2) 문서 파서 DLL 빌드 — $sdpRoot"
Push-Location $sdpRoot
git log --oneline -1
Run "문서 파서 DLL 빌드" { cargo build --release -p sdp-ffi -p sdp-cli }
Pop-Location
$sdpDll = Join-Path $sdpRoot "target\release\struct_docparse.dll"
if (-not (Test-Path $sdpDll)) { throw "[error]문서 파서 DLL 이 없습니다: $sdpDll" }

#==============================================================
# 3) SimpleRAG 시험 · 빌드
#==============================================================
Step "3) SimpleRAG 시험 · 빌드"
Push-Location $rust
Run "cargo test" { cargo test --release -p simplerag --lib }
Run "cargo build" { cargo build --release }
Pop-Location

#==============================================================
# 4) dist-rust 조립
#==============================================================
Step "4) dist-rust 조립"
New-Item -ItemType Directory -Force $dist | Out-Null
# 4-1) 지난 판 파일 전부(제거 프로그램 unins000.* 는 뺀다)
Get-ChildItem $baseDir -Exclude "unins000.*" | ForEach-Object { Copy-Item $_.FullName $dist -Recurse -Force }
# 4-2) 새 exe 두 개 · 새 문서 파서 DLL
foreach ($exe in "simplerag-rs.exe", "MoAISearch.exe") { Copy-Item (Join-Path $rust "target\release\$exe") $dist -Force }
Copy-Item $sdpDll $dist -Force
# 4-3) OCR 모델 — 문서 파서 저장소의 것으로(0.7.0 은 0.1.7 과 같은 모델이지만, 바뀌면 따라가게)
Copy-Item (Join-Path $sdpRoot "models\ocr\*") (Join-Path $dist "models\ocr") -Force
# 4-4) 기본 사전 · 사용 설명서(가장 최근 것을 날짜 없는 이름으로)
Copy-Item (Join-Path $root "synonyms.default.yaml") $dist -Force
Copy-Item (Join-Path $root "people.default.yaml") $dist -Force
$man = Get-ChildItem (Join-Path $root "doc") -Filter "MoAISearch-사용자-설명서-*.html" | Sort-Object Name | Select-Object -Last 1
New-Item -ItemType Directory -Force "$dist\doc" | Out-Null
Copy-Item $man.FullName "$dist\doc\MoAISearch-사용자-설명서.html" -Force
# 4-5) 설치 파일에 들어갈 파일이 모두 있는지 — 하나라도 없으면 Inno Setup 이 멈춘다
foreach ($f in "MoAISearch.exe", "simplerag-rs.exe", "struct_docparse.dll", "onnxruntime.dll", "pdfium.dll", "config.yaml",
               "vcruntime140.dll", "LICENSES_MODELS.txt", "LICENSES_THIRD_PARTY.txt", "models\Qwen3-1.7B-Q4_K_M.gguf") {
    if (-not (Test-Path (Join-Path $dist $f))) { throw "[error]dist-rust 에 없음: $f" }
}
Get-ChildItem $dist -Recurse -File | Select-Object @{n = "Path"; e = { $_.FullName.Substring($dist.Length + 1) } }, Length | Format-Table -AutoSize | Out-String -Width 200

#==============================================================
# 5) 연기 시험 — 배포본 사본에서 색인 · 검색 · 질문
#==============================================================
Step "5) 연기 시험"
$smoke = Join-Path $work "smoke"
$smokeApp = Join-Path $smoke "app"                     # 배포본 사본(dist-rust 에 색인이 남지 않게)
$smokeDocs = Join-Path $smoke "docs"                   # 시험 문서 — 문서 파서 저장소 tests\samples
New-Item -ItemType Directory -Force $smokeApp, $smokeDocs | Out-Null
Copy-Item "$dist\*" $smokeApp -Recurse -Force
Copy-Item (Join-Path $sdpRoot "tests\samples\*") $smokeDocs -Recurse -Force
$cli = Join-Path $smokeApp "simplerag-rs.exe"
& $cli status    # 빈 색인이라 실패할 수 있다 — 종료 코드는 보지 않는다
Run "index" { & $cli index --dir $smokeDocs }
Run "status(색인 뒤)" { & $cli status }
Run "search" { & $cli search "보고서" }
# 답변 생성까지 — CPU 로 Qwen3-1.7B (몇십 초)
Run "ask" { & $cli ask "이 문서들은 무엇에 관한 것인가요?" }

# 5-2) 올림 시험 — 지난 판으로 만든 색인을 새 판이 재구축 없이 이어 쓰는지(블록 · 청킹 버전만 올라감)
$upApp = Join-Path $smoke "upgrade"
New-Item -ItemType Directory -Force $upApp | Out-Null
Get-ChildItem $baseDir -Exclude "unins000.*" | ForEach-Object { Copy-Item $_.FullName $upApp -Recurse -Force }
$upCli = Join-Path $upApp "simplerag-rs.exe"
Run "지난 판 index" { & $upCli index --dir $smokeDocs }
foreach ($f in "simplerag-rs.exe", "MoAISearch.exe", "struct_docparse.dll") { Copy-Item (Join-Path $dist $f) $upApp -Force }
# 문서 하나를 고쳐(시각만 바꿈) 새 판이 증분 색인하게 한다
(Get-ChildItem $smokeDocs -Filter "*.docx" | Select-Object -First 1).LastWriteTime = Get-Date
Run "새 판 index(이어 쓰기)" { & $upCli index --dir $smokeDocs }
Run "새 판 search" { & $upCli search "보고서" }

#==============================================================
# 6) 설치 파일 만들기 → 조용히 설치해 확인
#==============================================================
Step "6) 설치 파일 만들기"
# Inno Setup 6 — 없으면 choco 로, 한국어 메시지 파일이 없으면 Inno Setup 저장소의 것을 받는다
$iscc = @("${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe", "$env:ProgramFiles\Inno Setup 6\ISCC.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $iscc) {
    Run "Inno Setup 설치" { choco install innosetup -y --no-progress }
    $iscc = @("${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe", "$env:ProgramFiles\Inno Setup 6\ISCC.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
}
$korean = Join-Path (Split-Path $iscc -Parent) "Languages\Korean.isl"
if (-not (Test-Path $korean)) {
    Invoke-WebRequest "https://raw.githubusercontent.com/jrsoftware/issrc/main/Files/Languages/Korean.isl" -OutFile $korean
}
Run "설치 파일" { powershell -ExecutionPolicy Bypass -File (Join-Path $rust "build_installer.ps1") }
$ver = (Select-String -Path (Join-Path $rust "ragsearchbox\Cargo.toml") -Pattern '^version = "(.+)"').Matches[0].Groups[1].Value
$setup = Join-Path $dist "MoAISearch_Setup_$ver.exe"
"설치 파일: $setup ($([math]::Round((Get-Item $setup).Length / 1MB)) MB)"

# 새 설치 파일을 다른 폴더에 조용히 설치 → 버전 · DLL 확인
$newDir = Join-Path $work "installed"
$p = Start-Process $setup -ArgumentList "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/TASKS=`"`"", "/DIR=`"$newDir`"" -Wait -PassThru
if ($p.ExitCode -ne 0) { throw "[error]새 설치 파일 설치 실패 (종료 코드 $($p.ExitCode))" }
foreach ($exe in "MoAISearch.exe", "simplerag-rs.exe") { "$exe 파일 버전: $((Get-Item (Join-Path $newDir $exe)).VersionInfo.FileVersion)" }
Run "설치본 status" { & (Join-Path $newDir "simplerag-rs.exe") status }
"완료"
