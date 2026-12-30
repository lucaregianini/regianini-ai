# Builds windows\dist\RegianiniAI.exe. Close the app first if it is open.
Set-Location $PSScriptRoot
dotnet publish LocalAI.csproj -c Release -o dist --nologo -v minimal
exit $LASTEXITCODE
