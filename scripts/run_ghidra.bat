@echo off
setlocal
set JAVA_HOME=C:\Users\ovis1\tools\jdk-21.0.12.1+1
set PATH=%JAVA_HOME%\bin;%PATH%
if exist C:\Users\ovis1\pepsi\proj\P.gpr del /q C:\Users\ovis1\pepsi\proj\P.gpr
if exist C:\Users\ovis1\pepsi\proj\P.rep rmdir /s /q C:\Users\ovis1\pepsi\proj\P.rep
if not exist C:\Users\ovis1\pepsi\proj mkdir C:\Users\ovis1\pepsi\proj
if not exist C:\Users\ovis1\pepsi\out\exe mkdir C:\Users\ovis1\pepsi\out\exe
if not exist C:\Users\ovis1\pepsi\out\dll mkdir C:\Users\ovis1\pepsi\out\dll

echo === [1/2] Ghidra headless: bluepepsi.exe ===
call C:\Users\ovis1\tools\ghidra_12.1.2_PUBLIC\support\analyzeHeadless.bat C:\Users\ovis1\pepsi\proj P -import C:\Users\ovis1\pepsi\bin\bluepepsi.exe -scriptPath C:\Users\ovis1\tools\ghscripts -postScript DumpAll.java C:/Users/ovis1/pepsi/out/exe -postScript DumpIndex.java C:/Users/ovis1/pepsi/out/exe
if errorlevel 1 exit /b 1

echo === [2/2] Ghidra headless: HISvHook.dll ===
call C:\Users\ovis1\tools\ghidra_12.1.2_PUBLIC\support\analyzeHeadless.bat C:\Users\ovis1\pepsi\proj P -import C:\Users\ovis1\pepsi\bin\HISvHook.dll -scriptPath C:\Users\ovis1\tools\ghscripts -postScript DumpAll.java C:/Users/ovis1/pepsi/out/dll -postScript DumpIndex.java C:/Users/ovis1/pepsi/out/dll
if errorlevel 1 exit /b 1

echo GHIDRA_ALL_DONE
