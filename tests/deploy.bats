#!/usr/bin/env bats
# scripts/deploy.sh against stand-ins for ssh and rsync that write down what they were asked and
# play a Pi: its login is deploy, its sudo rules know tvtv-show unless SUDO_RC says otherwise. One
# test runs the real rsync between two directories. Needs GNU tools and rsync: bats tests/deploy.bats
setup() {
  cd "$BATS_TEST_DIRNAME/.." || exit 1
  T=$BATS_TEST_TMPDIR
  PI_LOGIN=deploy # the deploying login on the made-up Pi
  export TVTV_ENV=$T/no-settings TVTV_DEPLOY_HOST=pi-test
  unset TVTV_SETUP_HOST TVTV_HOME TVTV_USER BC101_HOST BC101_SETUP_HOST BC101_DIR BC101_USER
  mkdir -p "$T/bin" "$T/units"
  cat > "$T/bin/ssh" << SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$T/ssh.calls"
shift
case \$* in
  *'"\$USER"'*) printf deploy ;;
  *'"\$HOME"'*) printf /home/$PI_LOGIN ;;
  'test -e /etc/sudoers.d/tvtv-show') exit \${SUDO_RC:-0} ;;
  'if [ -f '*) cat > /dev/null ;; # the dry run's unit diff reads the rendered unit
  'sudo tee '*) f=\${*#sudo tee }; f=\${f%% *}; cat > "$T/units/\${f##*/}" ;;
  'bash -s -- '*) cat > "$T/install.piped"; printf '%s\n' "\$4" > "$T/install.arg" ;;
esac
SH
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/rsync.calls"\n' "$T" > "$T/bin/rsync"
  chmod +x "$T/bin/ssh" "$T/bin/rsync"
  export PATH="$T/bin:$PATH"
}

@test "--setup: the copy goes to ~/tvtv-deploy/show-setup, with VERSION, and the command for it" {
  run scripts/deploy.sh --setup
  [ "$status" -eq 0 ]
  [[ $(cat "$T/rsync.calls") == "-rlpc --delete --rsync-path=mkdir -p tvtv-deploy/show-setup && rsync src slides system tools third_party Makefile "*"/VERSION pi-test:tvtv-deploy/show-setup/" ]]
  [[ $output == *"sudo /home/$PI_LOGIN/tvtv-deploy/show-setup/tools/setup-remote.sh --deployer deploy && sudo rm -rf /home/$PI_LOGIN/tvtv-deploy/show-setup"* ]]
}

@test "deploy -n: rsync only lists, by content and with no source times, nothing is written" {
  run scripts/deploy.sh -n
  [ "$status" -eq 0 ]
  [[ $(cat "$T/rsync.calls") == "-rlpcni --delete --rsync-path=sudo -u zapper rsync "*"/VERSION pi-test:/opt/tvtv/" ]]
  [[ $output == *"tvtv-show.service: unchanged"* ]]
  [ -z "$(ls "$T/units")" ]
}

@test "deploy: a Pi whose sudo rules predate tvtv-show is told to run --setup, nothing changes" {
  SUDO_RC=1 run scripts/deploy.sh
  [ "$status" -eq 1 ]
  [[ $output == *"no sudo rules for tvtv-show.socket: the Pi's setup predates it, run scripts/deploy.sh --setup"* ]]
  [ ! -e "$T/rsync.calls" ]
  [ -z "$(ls "$T/units")" ]
}

@test "deploy: tree as zapper, both units rendered, our own install.sh piped with the tree" {
  run scripts/deploy.sh
  [ "$status" -eq 0 ]
  [[ $(cat "$T/rsync.calls") == "-rlpc --delete --rsync-path=sudo -u zapper rsync "*"/VERSION pi-test:/opt/tvtv/" ]]
  grep -qx 'ExecStart=/opt/tvtv/bc101' "$T/units/tvtv-show.service"
  grep -qx 'User=zapper' "$T/units/tvtv-show.service"
  grep -qx 'ListenStream=/run/tvtv-show.sock' "$T/units/tvtv-show.socket"
  grep -qx 'SocketUser=zapper' "$T/units/tvtv-show.socket"
  ! grep -q '@TVTV_' "$T/units/tvtv-show.service" "$T/units/tvtv-show.socket"
  cmp tools/install.sh "$T/install.piped"
  [ "$(cat "$T/install.arg")" = /opt/tvtv ]
  # the socket's unit file before the service's, which requires it
  [[ $(grep -n 'sudo tee' "$T/ssh.calls") == *"tvtv-show.socket"*"tvtv-show.service"* ]]
}

@test "deploy: the old .env names still lead to the same Pi" {
  unset TVTV_DEPLOY_HOST
  printf 'BC101_HOST=old-pi\nBC101_DIR=/opt/other\nBC101_USER=tv2\n' > "$T/settings"
  TVTV_ENV=$T/settings run scripts/deploy.sh
  [ "$status" -eq 0 ]
  [[ $output == *"note: BC101_HOST is now TVTV_DEPLOY_HOST"* ]]
  [[ $(cat "$T/rsync.calls") == "-rlpc --delete --rsync-path=sudo -u tv2 rsync "*" old-pi:/opt/other/" ]]
  grep -qx 'User=tv2' "$T/units/tvtv-show.service"
}

@test "setup-remote.sh copies the staged tree by content, with no source times, owner and group" {
  # --chown works through -o and -g, which not every rsync implies; watching it takes root, which
  # the test box does not have, so the call is pinned
  grep -qxF '  rsync -rlpcog --delete --chown="$U:$U" "${parts[@]}" "$DEST/"' tools/setup-remote.sh
}

@test "the rsync calls as they stand, run for real: a changed file gets a new time, an unchanged one keeps its own" {
  PATH=${PATH#"$T/bin:"} # the real rsync, not the stand-in
  local calls opts d n=0
  # the options of every call that writes, out of the scripts themselves (-n: the dry run)
  calls=$(sed -n 's/--rsync-path="[^"]*" //; s/^ *rsync \(-.*\) "\${[A-Za-z]*\[@\]}".*/\1/p' \
    scripts/deploy.sh tools/setup-remote.sh | grep -v '^-[a-z]*n')
  calls=${calls//'"$U:$U"'/$(id -un):$(id -gn)}
  while read -ra opts; do
    d=$T/$((++n))
    mkdir -p "$d/src"
    echo one > "$d/src/same"
    echo one > "$d/src/edit"
    touch -d 2020-01-01 "$d/src/same" "$d/src/edit"
    cp -a "$d/src" "$d/dst"           # the tree as it arrived once
    touch -d 2021-01-01 "$d/object"   # built from it
    echo two > "$d/src/edit"
    touch -d 2020-02-01 "$d/src/edit" # its own time: before the object
    touch -d 2022-01-01 "$d/src/same" # touched, not changed
    rsync "${opts[@]}" "$d/src/" "$d/dst/"
    [ "$(cat "$d/dst/edit")" = two ]
    [ "$d/dst/edit" -nt "$d/object" ]
    [ "$(stat -c %Y "$d/dst/same")" = "$(date -d 2020-01-01 +%s)" ]
  done <<< "$calls"
  [ "$n" -eq 3 ] # --setup, deploy, setup-remote.sh
}
