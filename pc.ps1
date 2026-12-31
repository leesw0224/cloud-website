# 내 PC(Windows)에서 실행한다.
# 사용법: pc.ps1 start|web|docker|https|outside|broken|fixed|inside|logs|myip|cleanup [서버 IP 또는 도메인]
param([string]$Step = '', [string]$Arg = '')

$here = $PSScriptRoot
$logs = Join-Path $here 'logs'
$ssh = Join-Path $HOME '.ssh'
$key = Join-Path $ssh 'site-key'
$ipFile = Join-Path $here 'server-ip.txt'
$isIp = '^\d{1,3}(\.\d{1,3}){3}$'
New-Item -ItemType Directory -Force $logs, $ssh | Out-Null

function Stop-Here($text) { Write-Host "[중단] $text"; exit 1 }
function Save($name) { process { "$_"; "$_" | Out-File (Join-Path $logs "pc-$name.txt") -Append -Encoding utf8 } }
function Now { "# 실행 시각: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')" }

function Get-MyIp {
    $mine = "$(curl.exe -4 -s --max-time 15 https://checkip.amazonaws.com)".Trim()
    if ($mine -notmatch $isIp) { Stop-Here '내 공인 IP를 알아내지 못했습니다. 인터넷 연결을 확인하세요.' }
    $mine
}

function Get-ServerIp {
    if ($Arg -match $isIp) { Set-Content $ipFile $Arg }
    if (-not (Test-Path $ipFile)) { Stop-Here '명령 끝에 서버의 공인 IP를 적어 주세요.' }
    "$(Get-Content $ipFile -TotalCount 1)".Trim()
}

function Copy-Command($text) {
    Set-Clipboard $text
    # Claude가 이 폴더에서 읽어 CloudShell에 대신 넣을 수 있게 파일로도 남긴다(비밀 키는 들어 있지 않다).
    Set-Content (Join-Path $here 'next-command.txt') $text -Encoding ascii
    Write-Host ''
    Write-Host '[완료] CloudShell에 넣을 명령을 복사했습니다. CloudShell 화면에서 Ctrl+V 후 Enter를 누르세요.'
}

function Invoke-Server($name, $extra) {
    $ip = Get-ServerIp
    if (-not (Test-Path $key)) { Stop-Here '먼저 start 단계를 실행하세요.' }
    $options = @('-i', $key, '-o', 'IdentitiesOnly=yes', '-o', 'StrictHostKeyChecking=accept-new', '-o', 'ConnectTimeout=15')
    $login = "ubuntu@$ip"
    ssh @options $login 'mkdir -p kit'
    if ($LASTEXITCODE -ne 0) { Stop-Here '서버에 접속하지 못했습니다. 집 IP가 바뀌었다면 myip 단계를 실행하세요. 아니면 위 영어 메시지를 보내 주세요.' }
    $files = 'server.sh', 'Dockerfile', '.dockerignore', 'nginx', 'site' | ForEach-Object { Join-Path $here $_ }
    scp -q -r @options @files "${login}:kit/"
    if ($LASTEXITCODE -ne 0) { Stop-Here '파일을 서버로 보내지 못했습니다.' }
    ssh @options $login "bash kit/server.sh $name $extra"
    $code = $LASTEXITCODE
    scp -q @options "${login}:log-$name.txt" (Join-Path $logs "server-$name.txt")
    if ($code -ne 0) { Stop-Here "서버 작업이 끝나지 않았습니다(종료 코드 $code). 위 화면을 보내 주세요." }
    Write-Host "로그 저장: logs\server-$name.txt"
}

function Test-Outside($name, $urls) {
    & {
        Now
        foreach ($url in $urls) {
            ''
            # /health는 본문(OK)까지, 페이지는 머리글만 기록한다.
            $show = if ($url -like '*/health') { '-i' } else { '-I' }
            "> curl.exe -sS $show --max-time 10 $url"
            curl.exe -sS $show --max-time 10 $url 2>&1
            "(종료 코드 $LASTEXITCODE)"
        }
    } | Save $name
}

switch ($Step) {
    'start' {
        if (-not (Test-Path $key)) {
            # PowerShell 버전에 따라 빈 암호를 넘기는 방법이 달라서 cmd로 실행한다.
            cmd /c "ssh-keygen -q -t ed25519 -N `"`" -C site-key -f `"$key`""
            if (-not (Test-Path "$key.pub")) { Stop-Here '키를 만들지 못했습니다. 위 메시지를 보내 주세요.' }
        }
        $mine = Get-MyIp
        $public = "$(Get-Content "$key.pub" -TotalCount 1)".Trim()
        & { Now; '비밀 키는 이 PC에만 있고, 공개 키만 AWS에 올린다.'; "> ssh-keygen -lf site-key.pub"; ssh-keygen -lf "$key.pub" } | Save 'start'
        Copy-Command "bash cloud.sh create $mine `"$public`""
    }
    'myip' { Copy-Command "bash cloud.sh myip $(Get-MyIp)" }
    { $_ -in 'web', 'docker', 'logs', 'inside' } { Invoke-Server $Step '' }
    'https' {
        $name = $Arg.Trim().ToLower() -replace '^https?://', '' -replace '/.*$', ''
        if ($name -notmatch '^[a-z0-9-]+(\.[a-z0-9-]+)+$' -or $name -match $isIp) { Stop-Here '명령 끝에 도메인을 적어 주세요. 예: https 내이름.duckdns.org' }
        $Arg = ''
        Invoke-Server 'https' $name
        Test-Outside 'https' @("https://$name/health", "http://$name/")
    }
    'outside' { $ip = Get-ServerIp; Test-Outside 'outside' @("http://$ip/health", "http://$ip/") }
    'broken' {
        $ip = Get-ServerIp
        Test-Outside 'broken' @("http://$ip/health")
        Invoke-Server 'inside' ''
        Copy-Item (Join-Path $logs 'server-inside.txt') (Join-Path $logs 'server-broken.txt') -Force
        Write-Host '밖에서는 실패하고 서버 안에서는 200이면 재현된 것입니다.'
    }
    'fixed' { $ip = Get-ServerIp; Test-Outside 'fixed' @("http://$ip/health") }
    'cleanup' {
        & {
            Now
            Remove-Item $key, "$key.pub" -Force -ErrorAction SilentlyContinue
            '> Test-Path site-key   (False면 지워진 것)'
            Test-Path $key
        } | Save 'cleanup'
    }
    default { Write-Host '사용법: pc.ps1 start|web|docker|https|outside|broken|fixed|inside|logs|myip|cleanup [서버 IP 또는 도메인]' }
}
