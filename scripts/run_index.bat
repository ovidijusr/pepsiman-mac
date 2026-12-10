@echo off
setlocal
set JAVA_HOME=C:\Users\ovis1\tools\jdk-21.0.12.1+1
set PATH=%JAVA_HOME%\bin;%PATH%
call C:\Users\ovis1\tools\ghidra_12.1.2_PUBLIC\support\analyzeHeadless.bat C:\Users\ovis1\pepsi\proj P -process bluepepsi.exe -noanalysis -scriptPath C:\Users\ovis1\tools\ghscripts -postScript DumpIndex.java C:/Users/ovis1/pepsi/out/exe
if errorlevel 1 exit /b 1
call C:\Users\ovis1\tools\ghidra_12.1.2_PUBLIC\support\analyzeHeadless.bat C:\Users\ovis1\pepsi\proj P -process HISvHook.dll -noanalysis -scriptPath C:\Users\ovis1\tools\ghscripts -postScript DumpIndex.java C:/Users/ovis1/pepsi/out/dll
if errorlevel 1 exit /b 1
echo INDEX_DONE
