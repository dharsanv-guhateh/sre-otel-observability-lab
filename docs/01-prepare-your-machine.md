# Module 01 - Prepare your machine

**Time:** about 20 minutes
**You will:** check that the machine can run the lab, install the base tools, get the lab files
(clone them on a new machine, update them on a machine that has them), and load the lab helpers.

Open a terminal on the lab machine (Ubuntu, or the Ubuntu app on Windows). All commands run as
your normal user; `sudo` asks for your password when it is needed.

## 1. Is this machine ready?

<!-- run: machine -->
```bash
. /etc/os-release && echo "OS: ${PRETTY_NAME}"
echo "CPU cores: $(nproc)"
free -h | sed -n 1,2p
df -h "$HOME" | tail -n 1
grep -qi microsoft /proc/version && echo "This is WSL" || echo "This is not WSL"
echo "PID 1 is: $(ps -p 1 -o comm=)"
```

Compare with the table in [Module 00](00-overview.md): Ubuntu, 16 GB RAM (8 GB works with the demo's
minimal mode; on WSL give it at least 8 GB), 30 GB free disk.
The last line must say **`systemd`**: every tool of the lab runs as a systemd service.

**On WSL, PID 1 is `init`, not `systemd`?** Turn systemd on, then restart WSL:

<!-- run: skip-test (WSL only) -->
```bash
printf '[boot]\nsystemd=true\n' | sudo tee /etc/wsl.conf
# then in Windows PowerShell:  wsl --shutdown     ... and open Ubuntu again
```

## 2. Updates and base tools

<!-- run: machine -->
```bash
sudo apt-get update
sudo DEBIAN_FRONTEND=noninteractive apt-get -y upgrade
sudo apt-get install -y curl jq git openssl ca-certificates gnupg tar iproute2
```

- `curl` downloads and tests HTTP endpoints, `jq` reads JSON answers.
- `openssl` makes the TLS certificates (Module 05); `gnupg` checks apt repository signatures.
- `iproute2` gives `ss`, which shows who listens on which port.

If the upgrade installed a new kernel, `/var/run/reboot-required` exists: reboot (on WSL:
`wsl --shutdown` in PowerShell) and open the terminal again.

## 3. Get the lab files

Choose the folder for the lab: `LAB_DIR`. The default is `~/sre-otel-observability-lab`; any other
folder works too. The same command works on a new machine (it clones) and on one that already has
the lab (it updates it, and never overwrites your own changes). If the folder already holds
something else (for example a clone of another branch of this repository), it stops and changes
nothing: set `LAB_DIR` to another folder and run the block again.

<!-- run: skip-test (the test harness copies the repository) -->
```bash
LAB_DIR=~/sre-otel-observability-lab          # or another folder, e.g. LAB_DIR=~/sre-otel-production-lab
LAB_BRANCH=sre-otel-production-linux
LAB_REPO=https://github.com/dharsanv-guhateh/sre-otel-observability-lab.git
if [ ! -e "$LAB_DIR" ]; then
  echo "New machine: cloning the lab into ${LAB_DIR}"
  git clone --branch "$LAB_BRANCH" "$LAB_REPO" "$LAB_DIR"
  git -C "$LAB_DIR" log -1 --format='Lab version: %h (%cd) %s'
elif [ "$(git -C "$LAB_DIR" branch --show-current 2>/dev/null)" = "$LAB_BRANCH" ]; then
  echo "The lab is already in ${LAB_DIR}: updating it"
  git -C "$LAB_DIR" pull --ff-only
  git -C "$LAB_DIR" log -1 --format='Lab version: %h (%cd) %s'
else
  echo "STOP: ${LAB_DIR} exists and is not this lab (branch ${LAB_BRANCH}). Nothing was changed."
  echo "      Set LAB_DIR to another folder, e.g. LAB_DIR=~/sre-otel-production-lab, and run this block again."
fi
```

If `git clone` asks for a **username**, the repository is private: ask your trainer for access
(then sign in with a GitHub personal access token as the password), or for a copy of the files.
If `git pull` refuses because of *local changes*, you edited a lab file: see them with
`git -C "$LAB_DIR" status`.

## 4. Load the lab helpers

`bin/lab-env.sh` loads the tool versions and your port choices, and adds a few helpers. Read it
first: it is short, and it installs nothing.

<!-- run: machine -->
```bash
cat "$LAB_DIR/bin/lab-env.sh"
cat "$LAB_DIR/versions.env"
```

Save the lab folder in `~/.bashrc`, so every new terminal knows `LAB_DIR` and loads the helpers;
then load them now. The two lines end with `# sre-lab`: running the block again replaces them, it
does not add them twice.

<!-- run: machine -->
```bash
sed -i '/# sre-lab$/d' ~/.bashrc
printf 'export LAB_DIR=%q   # sre-lab\nsource "$LAB_DIR/bin/lab-env.sh"   # sre-lab\n' "$LAB_DIR" >> ~/.bashrc
grep '# sre-lab$' ~/.bashrc
source "$LAB_DIR/bin/lab-env.sh"
echo "LAB_DIR=${LAB_DIR}"
type choose_port render lab_urls | grep 'is a function'
```

The helpers you will use:

| Helper | What it does |
|---|---|
| `choose_port NAME DEFAULT` | Takes `DEFAULT` if it is free, otherwise the next free port; saves `NAME=port` in `~/sre-lab.env` |
| `port_owner PORT` | Which program listens on `PORT` |
| `render FILE` | Prints `FILE` with every `@NAME@` replaced by your value; fails if one is missing |
| `wait_http URL` | Waits until a service answers |
| `lab_urls` | Every tool of the lab, its URL, and whether it answers |
| `os_curl PATH`, `grafana_curl PATH` | Call the OpenSearch or Grafana API as admin, without the password on the command line (Modules 05-08) |

## 5. Which ports are in use already?

Before installing anything that listens on a port, look at what already listens. `ss` lists the
listening (`-l`) TCP (`-t`) sockets, numerically (`-n`), with their program (`-p`, needs `sudo` to
see other users' programs):

<!-- run: machine -->
```bash
sudo ss -ltnp
```

Every later module checks its ports before it installs a tool.

**Question 1.1** - Two programs cannot listen on the same port and address. What error would the
second one get, and where would you find it for a systemd service?

## 6. Check your work

<!-- run: machine -->
```bash
"$LAB_DIR"/verify/verify-01-machine.sh
```

Every line must be `[ OK ]` (a `[WARN]` is advice, not a failure).

**Next:** [Module 02 - The application: the OpenTelemetry Demo shop](02-otel-demo-app.md)
