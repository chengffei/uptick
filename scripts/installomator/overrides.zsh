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
  print -r -- "$(clean "$label")	$(clean "$fakeArch")	$(clean "${name:-}")	$(clean "${appName:-}")	$(clean "${type:-}")	$(clean "${downloadURL:-}")	$(clean "${appNewVersion:-}")	$(clean "${expectedTeamID:-}")	$(clean "${versionKey:-}")"
  emitted=1
}
