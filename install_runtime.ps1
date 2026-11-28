param([switch]$CheckOnly, [switch]$PrepareOnly)
$ErrorActionPreference = 'Stop'
$env:PYTHONUTF8 = '1'
$env:PYTHONIOENCODING = 'utf-8'
$env:PYTHONNOUSERSITE = '1'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$root = [IO.Path]::GetFullPath($PSScriptRoot)
Set-Location -LiteralPath $root
$offlineLibraries = Test-Path -LiteralPath (Join-Path $root '离线运行环境\依赖清单.json') -PathType Leaf
$logDir = Join-Path $root '.install-logs'
New-Item -ItemType Directory -Path $logDir -Force | Out-Null
$logPath = Join-Path $logDir ('install-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.log')
$transcript = $false
$exitCode = 0

function Test-Python([string]$Path, [switch]$Virtual) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    $probe = "import sys,struct,venv,ensurepip; assert sys.version_info[:2]==(3,11) and struct.calcsize('P')==8"
    if ($Virtual) { $probe += "; import pip; assert sys.prefix!=sys.base_prefix; assert sys.flags.isolated; assert all('include-system-site-packages = true' not in line.lower() for line in open(sys.prefix+'/pyvenv.cfg',encoding='utf-8'))" }
    $expectedBase = Join-Path $root '.python'
    if ($Virtual -and (Test-Path -LiteralPath (Join-Path $expectedBase 'python.exe'))) {
        $probe += "; import pathlib; assert pathlib.Path(sys.base_prefix).resolve()==pathlib.Path(sys.argv[1]).resolve()"
    }
    try { & $Path -I -X utf8 -B -c $probe $expectedBase 2>$null | Out-Null; return ($LASTEXITCODE -eq 0) } catch { return $false }
}
function Move-Aside([string]$Path) {
    $absolute = [IO.Path]::GetFullPath($Path)
    if (-not $absolute.StartsWith($root + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { throw '环境备份路径超出软件目录。' }
    $destination = $absolute + '.unusable-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [Guid]::NewGuid().ToString('N').Substring(0,6)
    Move-Item -LiteralPath $absolute -Destination $destination
    Write-Host ('原有不可用环境已保留为：' + $destination)
}
function Install-LocalPython {
    $localDir = Join-Path $root '.python'
    $localExe = Join-Path $localDir 'python.exe'
    if (Test-Python $localExe) { return $localExe }
    $cache = Join-Path $root '.install-cache'
    New-Item -ItemType Directory -Path $cache -Force | Out-Null
    $archive = Join-Path $cache 'python.3.11.9.nupkg'
    $bundledArchive = Join-Path $root '离线运行环境\python.3.11.9.nupkg'
    if (Test-Path -LiteralPath $bundledArchive -PathType Leaf) { $archive = $bundledArchive; Write-Host '[1/4] 使用随包提供的 Python 离线安装包，无需下载。' }
    $expected = '9283876d58c017e0e846f95b490da3bca0fc0a6ee1134b2870677cfb7eec3c67'
    if ((Test-Path -LiteralPath $archive) -and ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $expected)) { Move-Aside $archive }
    if ($offlineLibraries -and -not (Test-Path -LiteralPath $archive -PathType Leaf)) { throw '缺少随包提供的 Python 离线安装包，请完整解压客户包。' }
    if (-not (Test-Path -LiteralPath $archive)) {
        Write-Host '[1/4] 正在下载本地 Python 3.11 x64（约 17 MB）……'
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $download = $archive + '.download-' + [Guid]::NewGuid().ToString('N')
        $downloaded = $false
        foreach ($attempt in 1..3) {
            try {
                Invoke-WebRequest -UseBasicParsing -Uri 'https://www.nuget.org/api/v2/package/python/3.11.9' -OutFile $download -TimeoutSec 120
                if ((Get-FileHash -LiteralPath $download -Algorithm SHA256).Hash -ne $expected) { throw 'Python 下载文件校验失败。' }
                Move-Item -LiteralPath $download -Destination $archive -Force
                $downloaded = $true
                break
            } catch {
                Write-Host ('下载尝试 ' + $attempt + ' 未完成：' + $_.Exception.Message) -ForegroundColor Yellow
            }
        }
        if (-not $downloaded) { throw '无法下载 Python。请检查网络后再次双击安装运行环境；不会改动系统 Python。' }
    }
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $expected) { throw 'Python 包校验失败，已停止安装。' }
    Write-Host '[1/4] 正在将 Python 安装到本软件文件夹……'
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $staging = Join-Path $cache ('python-stage-' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $staging | Out-Null
    $zip = [IO.Compression.ZipFile]::OpenRead($archive)
    try {
        foreach ($entry in $zip.Entries) {
            if (-not $entry.FullName.StartsWith('tools/', [StringComparison]::Ordinal)) { continue }
            $relative = $entry.FullName.Substring(6).Replace('/', [IO.Path]::DirectorySeparatorChar)
            if (-not $relative) { continue }
            $target = [IO.Path]::GetFullPath((Join-Path $staging $relative))
            if (-not $target.StartsWith($staging + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { throw 'Python 包内路径无效。' }
            if ($entry.FullName.EndsWith('/')) { New-Item -ItemType Directory -Path $target -Force | Out-Null; continue }
            New-Item -ItemType Directory -Path ([IO.Path]::GetDirectoryName($target)) -Force | Out-Null
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, $true)
        }
    } finally { $zip.Dispose() }
    if (-not (Test-Python (Join-Path $staging 'python.exe'))) { throw '本地 Python 解压或启动检查失败，请查看日志。' }
    if (Test-Path -LiteralPath $localDir) { Move-Aside $localDir }
    Move-Item -LiteralPath $staging -Destination $localDir
    if (-not (Test-Python $localExe)) { throw '本地 Python 启动失败。' }
    return $localExe
}

try {
    Start-Transcript -LiteralPath $logPath -Force | Out-Null
    $transcript = $true
    Write-Host 'SAR 海浪谱反演软件运行环境安装' -ForegroundColor Cyan
    Write-Host ('软件目录：' + $root)
    Write-Host ('安装日志：' + $logPath)
    if ($CheckOnly -and $PrepareOnly) { throw 'CheckOnly 与 PrepareOnly 不能同时使用。' }
    if (-not [Environment]::Is64BitOperatingSystem) { throw '本软件需要 64 位 Windows。' }
    if (-not (Test-Path -LiteralPath (Join-Path $root 'core'))) { throw '请先完整解压客户发布包，再运行安装程序，不要从压缩包预览窗口运行。' }
    if (-not $CheckOnly) {
        $temporary = Join-Path $root '.install-cache\tmp'
        New-Item -ItemType Directory -Path $temporary -Force | Out-Null
        $env:TEMP = $temporary
        $env:TMP = $temporary
    }
    $python = Join-Path $root '.venv\Scripts\python.exe'
    if (-not (Test-Python $python -Virtual)) {
        if ($CheckOnly) { throw '尚未创建可用的本地虚拟环境。请直接双击安装运行环境.cmd，程序会自动准备 Python、虚拟环境和依赖。' }
        $basePython = Install-LocalPython
        if ($offlineLibraries) {
            Write-Host '[2/4] 正在校验随包复制的依赖库……'
            $verify = "import sys,pathlib,json,hashlib; r=pathlib.Path(sys.argv[1]); p=json.loads((r/'core/engine/runtime.policy.json').read_text(encoding='utf-8')); site=r/'.venv/Lib/site-packages'; assert all((site/f).is_file() and hashlib.sha256((site/f).read_bytes()).hexdigest()==h for f,h in p['files'].items()), 'Offline dependencies incomplete or modified'"
            & $basePython -I -S -X utf8 -B -c $verify $root
            if ($LASTEXITCODE -ne 0) { throw '随包依赖库不完整或已被修改，请完整解压客户包。' }
        } elseif (Test-Path -LiteralPath (Join-Path $root '.venv')) { Move-Aside (Join-Path $root '.venv') }
        Write-Host '[2/4] 正在创建本文件夹内的专用虚拟环境……'
        if ($offlineLibraries) { & $basePython -I -X utf8 -B -m venv --without-pip (Join-Path $root '.venv') } else { & $basePython -I -X utf8 -B -m venv (Join-Path $root '.venv') }
        if ($LASTEXITCODE -ne 0) { throw '创建虚拟环境失败。请关闭软件，并确认软件文件夹可写、磁盘空间充足。' }
        if (-not (Test-Python $python -Virtual)) { throw '虚拟环境创建后校验失败。' }
    } else { Write-Host '已检测到可用的专用虚拟环境，将继续使用。' }
    & $python -I -X utf8 -B -c "import sys;print('Python:',sys.version.split()[0]);print('虚拟环境:',sys.prefix);print('基础Python:',sys.base_prefix)"
    if ($LASTEXITCODE -ne 0) { throw 'Python 信息检查失败。' }
    if ($CheckOnly) {
        Write-Host 'Python 与虚拟环境检查通过；本次未下载、创建环境或安装依赖。' -ForegroundColor Green
    } elseif ($PrepareOnly) {
        Write-Host '本地 Python 与虚拟环境已准备完成；本次未安装依赖。' -ForegroundColor Green
    } else {
        $cache = Join-Path $root '.install-cache'
        New-Item -ItemType Directory -Path $cache -Force | Out-Null
        if ($offlineLibraries) {
            Write-Host '[3/4] 已使用随包提供的依赖库，无需联网或下载。'
        } else {
        Write-Host '[3/4] 正在安装依赖（首次下载较大，请保持联网并勿关闭窗口）……'
        $lock = Join-Path $root 'requirements-runtime.lock.txt'
        if (-not (Test-Path -LiteralPath $lock)) { throw '缺少 requirements-runtime.lock.txt，请重新完整解压发布包。' }
        & $python -I -X utf8 -B -m pip --isolated install --only-binary=:all: --no-compile --disable-pip-version-check --no-input --retries 2 --timeout 30 --cache-dir (Join-Path $cache 'pip') -r $lock
        if ($LASTEXITCODE -ne 0) { throw '依赖安装未完成。请检查网络后再次双击安装，可继续利用下载缓存。详情见安装日志。' }
        }
        Write-Host '[4/4] 正在检查依赖……'
        & $python -I -X utf8 -B -c "import numpy,scipy,torch,torchvision,cv2,skimage,h5py,rasterio,tifffile,fastapi,uvicorn,pydantic,cryptography,multipart;print('依赖导入检查通过')"
        if ($LASTEXITCODE -ne 0) { throw '依赖导入检查失败，请查看日志。' }
        & (Join-Path $root 'core\engine\sar_engine.exe') --check-runtime
        if ($LASTEXITCODE -ne 0) { throw '运行环境校验未通过。请查看 runtime-verification.log；不要跳过校验。' }
        Write-Host '安装完成！请双击海浪谱反演.exe，模型参数已随包提供，无需配置。' -ForegroundColor Green
    }
} catch {
    $exitCode = 1
    Write-Host ('安装未完成：' + $_.Exception.Message) -ForegroundColor Red
    Write-Host ('请查看日志：' + $logPath)
} finally {
    if ($transcript) { Stop-Transcript | Out-Null }
}
exit $exitCode