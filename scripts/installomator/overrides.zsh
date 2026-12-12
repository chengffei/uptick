# Sourced into the resolver after Installomator's functions.sh.
arch() { echo "$fakeArch"; }
cpu_arch="$fakeArch"
printlog() { :; }
cleanupAndExit() { emit; exit 0; }
displaydialog() { :; }
displaynotification() { :; }
emit() {
  local clean
  clean() { print -rn -- "${1//[$'\t\n\r']/ }"; }
  # Labels that download an installer app (Logitech G HUB) name it in installerTool or CLIInstaller.
  local installer="${installerTool:-${${CLIInstaller:-}%%.app/*}}"
  [[ -n "$installer" && "$installer" != *.app ]] && installer="$installer.app"
  print -r -- "$(clean "$label")	$(clean "$fakeArch")	$(clean "${name:-}")	$(clean "${appName:-}")	$(clean "${type:-}")	$(clean "${downloadURL:-}")	$(clean "${appNewVersion:-}")	$(clean "${expectedTeamID:-}")	$(clean "${versionKey:-}")	$(clean "$installer")"
  emitted=1
}
