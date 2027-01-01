function Install-Lanro {
    param($program)
    if ($program -notin 'lanroc','lanros','lanro-desktop') { throw 'Expected lanroc, lanros or lanro-desktop' }
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    function Receive-Archive($source, $stream) {
        $offset = $stream.Length
        $uri = $source.Url
        if ($source.Parts -gt 1) {
            $number = [long][Math]::Floor($offset / $pin.PartSize) + 1
            $uri = '{0}.{1:D3}' -f $uri, $number
            $offset = $offset % $pin.PartSize
        } elseif ($offset) {
            $uri = $uri -replace '\?parts=1$', ''
        }
        $request = [Net.WebRequest]::CreateHttp($uri)
        $request.Timeout = 8000
        $request.ReadWriteTimeout = 8000
        if ($offset) { $request.AddRange([long]$offset) }
        $response = $request.GetResponse()
        try {
            if ($response.ResponseUri.AbsoluteUri -eq "$($pin.Mirror).001") {
                $source.Url = $pin.Mirror
                $source.Parts = $pin.Parts
            }
            $body = $response.GetResponseStream()
            if ($response.StatusCode -eq 200 -and $offset) {
                # Ignore the repeated prefix if this server ignored Range.
                $buffer = [byte[]]::new(65536)
                while ($offset) {
                    $n = $body.Read($buffer, 0, [Math]::Min([long]$buffer.Length, $offset))
                    if (!$n) { return }
                    $offset -= $n
                }
            }
            $body.CopyTo($stream)
        } finally { $response.Dispose() }
    }
    $version = "0.9.18"
$releases = "https://lanro.net/download/"
$arches = @{
    "AMD64" = "amd64"
    "ARM64" = "arm64"
    "x86" = "386"
}
$packages = @{
    "0.9.18/lanro-desktop/amd64" = @{Urls=@("https://lanro.net/dl/v0.9.18/lanro-desktop-0.9.18-windows-amd64.msi?parts=1","https://github.com/djylb/lanro/releases/download/v0.9.18/lanro-desktop-0.9.18-windows-amd64.msi","https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanro-desktop-0.9.18-windows-amd64.msi"); Sum="d7c3e85197bbc332a1b3f058f51c25df5e28e60605a7a422e72fc1acb567c69a"; Mirror="https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanro-desktop-0.9.18-windows-amd64.msi"; Parts=12; Size=46989312; PartSize=4194304; PartSums="b9c1c59f5bbdff2261ef957b0102081c5af3bb501942388298e70152831068c6 82c454c23212c1af6052a099b8985bafe83f9245913b45712ac0eb05f352453f 524b7bcc14a6d0383ec9f589ecebcb3945f28e2ab5ff1101e277eadd48968506 b9c86c300f0d349d0ac7d6872e8436e19b2fad911a858c06c27b0d32f763dfb9 6954937b9f5b2c70f5e62b3ce728f1ef6606ebbb1558970b27e81f4a7d02fc43 b13ba0fb1a0c99d5f9d8d1af2aab6b3bd0cd29039941266bdcf0bfe5c5985d47 93c9962c095d41ec515c73194e98dfb417413065aca4eec5b97f5bcb3c1c087f 45bcc5ab3fb0168cf952d9b58ebe91ea9977b016453043940027391e3950fee0 aefec1dd70ae1f0de236ff37cce0f471ed0bcf273ae95081fe4a81b5c63d7910 27dfcbe4519b43b7b36c26a30fe4d71514e86cc340b4b51666310ebafbb885dd 4823242b6a27b2777fb4e024786c3cf13f46146d42746da4ab73f7a9f119c37b 319c3bf8eb3eb735abfcd244eb72fcde39e14a95c6129bec056adb0e15380e6a".Split(' ')}
    "0.9.17/lanro-desktop/amd64" = @{Urls=@("https://lanro.net/dl/v0.9.17/lanro-desktop-0.9.17-windows-amd64.msi?parts=1","https://github.com/djylb/lanro/releases/download/v0.9.17/lanro-desktop-0.9.17-windows-amd64.msi","https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanro-desktop-0.9.17-windows-amd64.msi"); Sum="eac05cdd989c7585dd590cc9dba591d8ae5d7a1775f9e30355a50827259388aa"; Mirror="https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanro-desktop-0.9.17-windows-amd64.msi"; Parts=12; Size=46985216; PartSize=4194304; PartSums="ca532a39bd114255ff83d5b7f51b7116bdac84372a2be4837dc726c67b3ada84 1e30e7525f6c95414a143ca0063fdf40bc7a52b243ed9f63a30b826c3302c212 6102d4e63bd45ca0473e6767b865845dec928617d59c71341bdf189bd1e0428b 6b5bd0b7f3091ca6476fe8ff95e629aefa33eb401766cd3c96f31d5e5139a31c efcbcde7b7ef527f6f20978d9a7bc0b75ae3500d81fee635840f903e434d7a29 2c92e633cc956f469f9144483c00a4d09c96f2c6e803f191371becac63d4b536 c306fb38a80eec02421eff5e0048c0c679f96065c81344f0d7553a6b132b02a9 4f444e6b689c2fcd967bc36ed27466d50768caa86620e87863539093607db24c a4178fafb985507be7399a16a721bf2650b8b6d8cf5fcc33e42995af3ac4b609 2551fb02cee796eaf4707368859f5afbfccfb76c048a9aff4272d3efa58290ef 9f35efe3c26b197fb651a66f982c783dc76f2123eef59f316c3010ff9cdd87a6 41a3c70ae7541e0ee82f1a390db54c4884d964dd1f7635c0c93291933cddc5b8".Split(' ')}
    "0.9.18/lanro-desktop-user/amd64" = @{Urls=@("https://lanro.net/dl/v0.9.18/lanro-desktop-0.9.18-windows-amd64.zip?parts=1","https://github.com/djylb/lanro/releases/download/v0.9.18/lanro-desktop-0.9.18-windows-amd64.zip","https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanro-desktop-0.9.18-windows-amd64.zip"); Sum="0bad3abef9adf3e0e22f327bc241fe50cae30c3d21b8844498ce9b74bdb29caf"; Mirror="https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanro-desktop-0.9.18-windows-amd64.zip"; Parts=10; Size=41411763; PartSize=4194304; PartSums="2c034fddcd6f1ceae2ad5888c9bd477c5b3569a4e641178cf37b1b67930c1e98 7958be5d8e2d32e548151ebbd0e26332388b5fa91501f004f9ec22f12e4c39f6 907cb8819da33ac09c36e80cd8349ed191c50f32056347c2542db0dc40fba157 8eecee9b95bc80f18b74a4f2306ac69b81b7e5bf98ad591e8360113181daf17c 03cb061626c1a40807cdc525b71efe7efd1e77c02b1d8e3a1119da9780014c10 eb266b2300baf14bd2693f0bdf2317496ddafb93cbd56436bab2a88409ab45e6 1d68453a322138269ed09ecfab22ddd9a0bbd8877b34fb869a2bc049ea8be136 b0948dd6cbe27045279886627ab4fc7087ea1764ee7ce5581b2a1fea2db7da4b 9e5a56f163f33f402953be75620210db445be837e7eeaed808426a063b6ffd7a 9b3d0b0e13fc3b142beff3a70b29e2aed32b46064eacc1ba3038e8bb5ac2ed86".Split(' ')}
    "0.9.17/lanro-desktop-user/amd64" = @{Urls=@("https://lanro.net/dl/v0.9.17/lanro-desktop-0.9.17-windows-amd64.zip?parts=1","https://github.com/djylb/lanro/releases/download/v0.9.17/lanro-desktop-0.9.17-windows-amd64.zip","https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanro-desktop-0.9.17-windows-amd64.zip"); Sum="5328b8b9e8a7b2bdf71794065127d4afad4dd0a235f0193374e0db58a64c80dd"; Mirror="https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanro-desktop-0.9.17-windows-amd64.zip"; Parts=10; Size=41412526; PartSize=4194304; PartSums="9384e6f89125b1707091471c31b9dceb3a397d1c1387aa5a4448767e03987f42 0c876d4709d636aec730e014d6ee3257b885f84eb08cafd79f4e92b0f38e8f8c 445712a42aa73ae2659ef0e3ef4c97c61d39caf7e8a52f1658a026e8c29fcf2f 46c4374f737d2502ac0842e7498afff99f2362cc466e41eb259d227bcd6840ab 3c5f6faa1ba1603d6ecd728086908db96a25ff2ef2a3bda4d8181c4ef4e64aa3 0f9f0ec4e0274b6f6ef66f0bcfaf10976d8b6bf4a79965f4b4a47835b16b0413 58c545c2e421ebb8e8650c4cf860eadb86dbdddfbf41c4b873cce8f8b007cba3 26a39e74e5904ea8e54885379c7b03f9dc071791390c424b498fa07d538af00c 6394df76a2b3f07e58138e2a7781e0d7c896932aebb1cd26990679466dc45ebd ffefd05cf9840c1f6f21473e2935cf12d8863f298e3a451c23ad04f5cd32e3a6".Split(' ')}
    "0.9.18/lanroc/amd64" = @{Urls=@("https://lanro.net/dl/v0.9.18/lanroc-windows-amd64.zip?parts=1","https://github.com/djylb/lanro/releases/download/v0.9.18/lanroc-windows-amd64.zip","https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanroc-windows-amd64.zip"); Sum="34b045a9b4cca6724a01605d0957234e091a00ebe953b5412f44be1dcab9d0cd"; Mirror="https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanroc-windows-amd64.zip"; Parts=8; Size=30998874; PartSize=4194304; PartSums="ff7f0238102af7674b85f9f52309d59a8728d96079fd6a45044c0e355243ed98 08ffb7b6062561c59edbdd3f401acbf61f75f2e23b7f86dacf8b6b2a237e27d9 e746597b9753ba88336bda21c19d7a35cd67ddbab85d0fee7386afea6564cd34 d0d375b334de74cf723e5745ee1ee6446a47f7981ef99a4a961c53837852598c dd92ab940b4076afa5acc82502da936183df495c51be2136f7e5a95b58f3c044 4a7853830964e8ddc94d6171ee06b5c11ef1ced0d0cff39ccf7b4737355964d2 89ba33c597b445ace4186a01e0b4b206e9a5e8b39164e057b89c4673040ffc6f 527ceb1e5f8b69e5c17d28d7b3dcf7313b89537fe512aa91450407e0f6d24f56".Split(' ')}
    "0.9.17/lanroc/amd64" = @{Urls=@("https://lanro.net/dl/v0.9.17/lanroc-windows-amd64.zip?parts=1","https://github.com/djylb/lanro/releases/download/v0.9.17/lanroc-windows-amd64.zip","https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanroc-windows-amd64.zip"); Sum="2f821cec441aea666dd197cb4673234dd5d199dc662718142f3bf5d0d7ead689"; Mirror="https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanroc-windows-amd64.zip"; Parts=8; Size=30997284; PartSize=4194304; PartSums="4a57b244ab6a434a5867113cc433a19cb2368a9ec6822a1923ba3378fb578672 ce3f3165d64a1213dacdd7071f931183927e5fccaf68c0fca90c4c3d1c9bcaad 8c411a50e181e1c5a246a68dff51b907f051323d340e0d960daf66f248ea0626 85f7cd6c5d2661d21dbfcd0da23671b9b2334bbcd513f1c1dfb20fd583f9be03 d2361a11059a13d6bcd6904b33e7f7ce20c7024b6d82386665f351cbf6b64233 b5ebdb7d47a03e4f8627f079cb256ae4e4c82be9a14a874a907433ac2c813f4d 422f453ab1c7ec1614a8f8e0175ae3d5d2936b483bddfc14af19c8579ff8e48c b503f4a0cf01dd4367da1dd2ea412174fb5e82d57bc696dc17da143cd3b87a24".Split(' ')}
    "0.9.18/lanros/amd64" = @{Urls=@("https://lanro.net/dl/v0.9.18/lanros-windows-amd64.zip?parts=1","https://github.com/djylb/lanro/releases/download/v0.9.18/lanros-windows-amd64.zip","https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanros-windows-amd64.zip"); Sum="8be766bfc65176c43bd9e7775090bd85d075b2ec53497c1d1d944b00f8faeea5"; Mirror="https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.18/lanros-windows-amd64.zip"; Parts=12; Size=49902971; PartSize=4194304; PartSums="e95285661ccf283e22334944d726d030f5d7fe1f363a7cf72f0b782a07759deb 6c7fd9ffc6cfecd765c4e3ff5d67aa86245b3fed5def5b0394c6807ee6b7250b 6b2e28747ea4093c09eae4a21cbda5c98bc0b6e51b9fd39ab33e7fcb6102e5cc ce6b8582e4999cf4ef1023ce5a3768d543db866ee36b244f825ad48fe3111b87 03bb9a17103002b79a38add8d66fd04253c6fb58a431a312aae9e7d9d2c0a9d3 e887c1d32dfa740df666506eb208f4a6dd6eb548af957060d62662770b8f7d64 09c0e553344c950dc5173af5b8f576c1a5770daf4af220fd606c2cefd5f47135 91d0c2aeab4c60780ff2b34e6aa3312c458282895361670d4ccc2f460d2f6491 7ecfedd9acc30058f28a6106432f65c9525b4f16f4c9db1bd97b0cfa2a4b2410 422d1ca2a156ddb4d845b67b15830d89452e5a97e6b9e8ec8f9c1d0b6d11f855 73f7bad1eeb72bfd5891bfb84157996babb83b84277f48c3acfb3dd75de3b520 7674f5c2e581b7b760519eff1af8f50bd87534a18b896873588d4f4b63104652".Split(' ')}
    "0.9.17/lanros/amd64" = @{Urls=@("https://lanro.net/dl/v0.9.17/lanros-windows-amd64.zip?parts=1","https://github.com/djylb/lanro/releases/download/v0.9.17/lanros-windows-amd64.zip","https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanros-windows-amd64.zip"); Sum="b9403afdb44959e45a58e0640f445a3187d42afc09a17a93e3cdb877fb8f71f5"; Mirror="https://cdn.jsdelivr.net/gh/djylb/lanro-mirror@v0.9.17/lanros-windows-amd64.zip"; Parts=12; Size=49897640; PartSize=4194304; PartSums="1d912c1b6e181328f316833f4efb6faf717ae0c684fe252ba07893899082e3b1 feb33f23433703755072ee6257efc65bb2e75c01d33d66bb8659e4b88e5956f6 0d0abef2822e971c651a8347cc7da4d5e22daaaabdeebdc3fdc6a17ed109ae82 87fb36cb72a5c9a18665132ac7140e888ff2591a8242b0ad664e40f86f79b943 2cfd9b9e6a7c364211b89ca4520cdbbe67c68739c8e4640ec46646571c5a2580 b6e7ff9908cfd25f4e7eac73a4d575801e3493ebec1e571ea7d4d442881cd12c 169c5fe5d45c9e6fd944ab36af96a63a143aa0c49f23a684e6cfc216d8f33f97 6091a48558711017e6db68ea3526f6db2c4221299e256678b8704c04c95e75bc 88fd1c9087ef98b2b65b5f8fb5bd2ad1d06471466bb752b3dc67974c8e9ceb35 2148b6d4b64a861189a5899e2c03e1bca95dc61f6538939f6420fa63775693b6 e3ec8a6adc652f3b65a4ac994b2b26feaad8b85a20ad91fdf998522f43442173 78b074c951e38dfcc3aea53ec15cee74b1b0a13f4be0b43ff74bb1b9226c652e".Split(' ')}
}
    $options = [Collections.Generic.List[string]]::new()
    $mirrors = @()
    $file = $null
    $force = $false
    for ($i = 0; $i -lt $args.Count; $i++) {
        $key = $args[$i]
        if ($key -eq '--allow-older') { throw 'Use --version to select an older release' }
        if ($key -eq '--uninstall') {
            $rest = $options.ToArray() + @($args | Select-Object -Skip ($i + 1))
            if ($file -or $rest -contains '--file') { throw 'cannot combine --file and --uninstall' }
            if ($program -eq 'lanro-desktop') { throw 'Open Lanro Desktop settings to uninstall / 请在 Lanro 桌面版设置中卸载' }
            & "$program.exe" uninstall @rest
            if ($LASTEXITCODE) { throw "Uninstall failed ($LASTEXITCODE)" }
            return
        }
        if ($key -in '--version','--file','--mirror') {
            $i++
            $value = $args[$i]
            if (!$value) { throw "Missing value for $key" }
            switch ($key) {
                '--version' { $version = $value; $force = $true }
                '--file'    { $file = $value }
                '--mirror'  {
                    if ($value -notmatch '^https?://') { throw 'Expected HTTP(S) mirror' }
                    $mirrors += $value.TrimEnd('/')
                }
            }
        } elseif ($key -ne '--') {
            $options.Add($key)
        }
    }
    $desktop = $program -eq 'lanro-desktop'
    $package = $program
    if ($desktop) {
        if ($options.Count -gt 1 -or ($options.Count -and $options[0] -notin '--user','--system')) {
            throw 'Choose --user or --system'
        }
        if ($options -contains '--user') { $package += '-user' }
    } elseif ($force) { $options.Insert(0, '--allow-older') }
    $cpu = $env:PROCESSOR_ARCHITECTURE
    if ($env:PROCESSOR_ARCHITEW6432) { $cpu = $env:PROCESSOR_ARCHITEW6432 }
    $a = $arches[[string]$cpu]
    if ($a -and [Environment]::OSVersion.Version.Major -eq 6 -and [Environment]::OSVersion.Version.Minor -eq 1) { $a += '/win7' }
    $pin = $packages["$version/$package/$a"]
    if (!$pin) { throw "Unsupported $program $version on Windows ($cpu). See $releases" }
    $d = Join-Path $env:TEMP ("$program-" + [guid]::NewGuid())
    New-Item -ItemType Directory $d -ErrorAction Stop | Out-Null
    $tls = $null
    try {
        if (!$file -and $PSVersionTable.PSEdition -eq 'Desktop') {
            $tls = [Net.ServicePointManager]::SecurityProtocol
            [Net.ServicePointManager]::SecurityProtocol = $tls -bor [Net.SecurityProtocolType]::Tls12
        }
        if ($file) { $file = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($file) }
        $z = Join-Path $d 'archive.zip'
        $name = $pin.Urls[0].Split('/')[-1].Split('?')[0]
        $sources = @()
        foreach ($base in $mirrors) {
            foreach ($url in "$base/$name", "$base/v$version/$name") {
                $sources += @{Url=$url; Parts=1}
                if ($pin.Parts -gt 1) { $sources += @{Url=$url; Parts=$pin.Parts} }
            }
        }
        foreach ($url in $pin.Urls) {
            $sources += @{Url=$url; Parts=1}
            if ($url -eq $pin.Mirror) { $sources[-1].Parts = $pin.Parts }
        }
        $ok = $false
        $stream = [IO.File]::Create($z)
        try {
            $idle = 0
            $damaged = $false
            while ($true) {
                $seen = $stream.Length
                foreach ($source in $sources) {
                    $initial = $stream.Length
                    do {
                        $before = $stream.Length
                        if ($file) {
                            $local = [IO.File]::OpenRead($file)
                            try { $local.CopyTo($stream) } finally { $local.Dispose() }
                        } else {
                            try { Receive-Archive $source $stream } catch { }
                            if ($stream.Length -le $before) { break }
                            if ($source.Parts -gt 1) {
                                $index = [long][Math]::Floor($before / $pin.PartSize)
                                $start = $index * $pin.PartSize
                                $end = [Math]::Min([long]$pin.Size, [long]($start + $pin.PartSize))
                                if ($stream.Length -lt $end) { continue }
                                $stream.Position = $start
                                $hash = [Security.Cryptography.SHA256]::Create()
                                try { $part = [BitConverter]::ToString($hash.ComputeHash($stream)).Replace('-', '') }
                                finally { $hash.Dispose() }
                                if ($stream.Length -ne $end -or $part -ne $pin.PartSums[$index]) {
                                    $damaged = $true
                                    $stream.SetLength($start)
                                    if ($initial -le $start) { break }
                                    $initial = $start
                                    continue
                                }
                            }
                            if ($stream.Length -lt $pin.Size) { continue }
                        }
                        $stream.Position = 0
                        $hash = [Security.Cryptography.SHA256]::Create()
                        try { $sum = [BitConverter]::ToString($hash.ComputeHash($stream)).Replace('-', '') }
                        finally { $hash.Dispose() }
                        if ($stream.Length -eq $pin.Size -and $sum -eq $pin.Sum) { $ok = $true; break }
                        $damaged = $true
                        $stream.SetLength(0)
                        if (!$initial) { break }
                        $initial = 0
                    } while (!$file)
                    if ($ok -or $file) { break }
                }
                # A connection that stalled keeps its prefix, so ask again.
                # Without one, or after wrong data, another round would not help.
                if ($ok -or $file -or $damaged -or !$stream.Length) { break }
                if ($stream.Length -gt $seen) { $idle = 0 } else { $idle++ }
                if ($idle -ge 4) { break }
                Start-Sleep -Seconds ($idle * 2 + 1)
            }
        } finally { $stream.Dispose() }
        if (!$ok) { throw "$program download failed or sha256 mismatch" }
        if ($desktop -and $package -eq $program) {
            $msi = Join-Path $d 'desktop.msi'
            Move-Item -LiteralPath $z -Destination $msi
            try { $installer = Start-Process -FilePath "$env:SystemRoot\System32\msiexec.exe" -ArgumentList ('/i "' + $msi + '" /norestart') -Wait -PassThru }
            catch { throw "$($_.Exception.Message) For a current-user installation use lanro-desktop --user" }
            if ($installer.ExitCode -notin 0,3010) { throw 'For a current-user installation use lanro-desktop --user' }
            return
        }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $dir = Join-Path $d 'extract'
        [IO.Compression.ZipFile]::ExtractToDirectory($z, $dir)
        if ($desktop) {
            $launcher = Start-Process -FilePath (Join-Path $dir 'lanro-gui.exe') -PassThru
            $launcher.WaitForExit()
            if ($launcher.ExitCode) { throw 'Could not install Lanro Desktop' }
            return
        }
        if ($options -notcontains '--json') { Write-Host "Installing $program $version via the service manager" }
        & (Join-Path $dir "$program.exe") install --refresh @options
        if ($LASTEXITCODE) { throw "$program failed ($LASTEXITCODE)" }
        # The client prints its own next steps, including the settings page.
        if ($program -ne 'lanroc' -and $options -notcontains '--json') { Write-Host "Ready. Run $program status" }
    } finally {
        if ($null -ne $tls) { [Net.ServicePointManager]::SecurityProtocol = $tls }
        Remove-Item -LiteralPath $d -Recurse -Force
    }
}
Install-Lanro @args
