@echo off
rem Started by HBCD_PE.ini once the desktop is up. Brings up SSH and a
rem loopback-only VNC server, then keeps the addresses on screen.
title winpe-remote
setlocal
set "R=%~dp0"
set "R=%R:~0,-1%"

if exist "%R%\drivers" (
  echo Loading drivers from %R%\drivers
  for /r "%R%\drivers" %%i in (*.inf) do drvload "%%i"
)
rem Windows' inbox nForce driver, netnvm64, fails to start (Code 10) on some
rem boards unless the adapter has a NetworkAddress set; it gets a random one.
for /f "delims=" %%k in ('reg query "HKLM\SYSTEM\CurrentControlSet\Control\Class\{4d36e972-e325-11ce-bfc1-08002be10318}" /s /f netnvm64.inf /d 2^>nul ^| findstr /b HKEY') do call :nforce "%%k"
wpeutil InitializeNetwork >nul
wpeutil DisableFirewall >nul

rem sshd reads __PROGRAMDATA__\ssh and writes its logs there, so it must be
rem on the writable X: drive rather than on the boot medium.
xcopy /e /i /q /y "%R%\OpenSSH" X:\Remote\OpenSSH >nul
xcopy /e /i /q /y "%R%\ssh" "%ProgramData%\ssh" >nul
icacls "%ProgramData%\ssh\ssh_host_ed25519_key" /inheritance:r /grant SYSTEM:F /grant Administrators:F >nul
rem Started from a console, sshd's unprivileged network child dies at DLL
rem initialisation (0xC0000142); as a service it works.
sc create sshd binPath= X:\Remote\OpenSSH\sshd.exe start= demand >nul
sc start sshd >nul

rem The boot medium can drop out while the PE runs, so the extras are
rem copied onto the RAM disk too.
if exist "%R%\extra" xcopy /e /i /q /y "%R%\extra" X:\Remote\extra >nul

xcopy /e /i /q /y "%R%\TightVNC" X:\Remote\TightVNC >nul
reg import "%R%\tightvnc.reg" >nul 2>&1
start "vnc" /min X:\Remote\TightVNC\tvnserver.exe -run

:show
cls
echo winpe-remote: SSH on port 22 (key login only), VNC on 127.0.0.1:5900
if exist X:\Remote\extra echo extra files: X:\Remote\extra
echo.
ipconfig | findstr /c:"IPv4"
echo.
sc query sshd | findstr STATE
netstat -an | findstr /c:"127.0.0.1:5900"
timeout /t 15 >nul
goto show

:nforce
reg query %1 /v NetworkAddress >nul 2>&1 && exit /b
rem A locally administered unicast address: 02 and five random bytes.
cmd /c exit %RANDOM%
set "a=%=ExitCode%"
cmd /c exit %RANDOM%
set "b=%=ExitCode%"
cmd /c exit %RANDOM%
set "c=%=ExitCode%"
reg add %1 /v NetworkAddress /t REG_SZ /d 02%a:~-4%%b:~-4%%c:~-2% /f >nul
for /f "tokens=2,*" %%a in ('reg query %1 /v DeviceInstanceID ^| findstr DeviceInstanceID') do pnputil /restart-device "%%b" >nul
exit /b
