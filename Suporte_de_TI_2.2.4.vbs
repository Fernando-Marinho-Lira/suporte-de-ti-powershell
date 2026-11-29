Option Explicit
Dim fso, shell, app, folder, script, ps, args, q, errMsg
Set fso = CreateObject("Scripting.FileSystemObject")
Set shell = CreateObject("WScript.Shell")
Set app = CreateObject("Shell.Application")
folder = fso.GetParentFolderName(WScript.ScriptFullName)
script = fso.BuildPath(folder, "Suporte_de_TI_2.2.4.ps1")
ps = shell.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe"
If Not fso.FileExists(script) Then
    MsgBox "Mantenha os arquivos VBS e PS1 na mesma pasta.", vbExclamation, "Suporte de TI"
    WScript.Quit 1
End If
If Not fso.FileExists(ps) Then
    MsgBox "Windows PowerShell nao encontrado.", vbCritical, "Suporte de TI"
    WScript.Quit 2
End If
q = Chr(34)
args = "-NoProfile -ExecutionPolicy Bypass -NoExit -File " & q & script & q
On Error Resume Next
app.ShellExecute ps, args, folder, "runas", 1
If Err.Number <> 0 Then
    errMsg = Err.Description
    Err.Clear
    MsgBox "Nao foi possivel iniciar o PowerShell como administrador: " & errMsg, vbExclamation, "Suporte de TI"
End If
On Error GoTo 0