# The lab

An AIX node in an emulator, joined to a one-node cluster in Docker, all on one computer. `../check.sh join` runs it from end to end; the parts are:

| | |
|---|---|
| `vm/` | starts AIX in QEMU and runs commands in it (`up.sh`, `sh.sh`, `down.sh`) |
| `cluster.sh` | makes the cluster: `kind` (Kubernetes 1.36) or `microshift` (4.20, built from OKD) |
| `node.sh` | installs the release on AIX and joins it, or removes it |
| `test.sh` | the checks |

```console
$ ./cluster.sh up microshift
$ vm/up.sh
$ ./node.sh join
$ KEEP=1 ./test.sh && ./test.sh reboot
$ ./node.sh leave; vm/down.sh; ./cluster.sh down
```

`env.sh` holds the settings, and where files are kept. The kubeconfig is `~/.cache/aixshift-lab/kubeconfig`; the scripts never use your own.

## What it needs

- macOS or Linux with 16 GB of memory and 20 GB of free disk. It has only been used on macOS, with Apple silicon.
- Docker, Go, `kubectl`, `helm`, `openssl`, `socat`, and `kind` for the kind cluster. The scripts fetch `oc` and `crane`.
- QEMU 10 or later with `qemu-system-ppc64`.
- AIX 7.2 TL4 or later, and a licence for it. AIX is IBM's, so no image of it is here.

## Making the AIX machine, once

It takes about an hour and a half, most of it waiting. POWER is emulated, without any acceleration.

1. `vm/run.sh install AIX-DISC-1.iso`, in a terminal of its own. It makes the disks in `~/aix-vm` (`AIXVM`).
2. Use the console with `vm/say.sh TEXT` and, in the menus, `vm/key.sh KEYS`. Or attach a terminal: `socat -,raw,echo=0 unix-connect:$HOME/aix-vm/console.sock`. Install on `hdisk0`.
3. After the installation AIX restarts from the disc again. Stop the script, and start `vm/run.sh disk`.
4. Accept the licences, and leave root without a password: `vm/up.sh` logs in on the console with the name only. The machine has no other way in, except for the agent below, from this computer.

An empty second disk, `spare1.qcow2`, is for TopoLVM. The scripts make the volume group `myvg` on it.

Two things about AIX in QEMU:

- AIX crashes on a warm restart there. So `run.sh` makes QEMU exit when AIX restarts, and starts it again.
- The script pauses the machine when less than 4 GB of disk is free, and resumes it above 6 GB. Look in `~/aix-vm/run.log` if it seems to hang.

## The network

The AIX machine cannot reach the network or the internet. Its card leads only to the API server, the service gateway and the registry of the lab cluster. Towards it lead a few ports on 127.0.0.1, listed in `env.sh`. On one of them an agent (`vm/agent`) runs scripts as root; it asks for a token that `vm/net.sh` makes.

For the cluster the node has the address 172.31.77.15. A small container has that address and passes the ports of the kubelet and the test application on to the machine.

## What the clusters are not

| | kind | MicroShift 4.20 |
|---|---|---|
| API server | Kubernetes | OpenShift's |
| SCC admission | no, only the type | yes |
| DNS, service CA | stand-ins | OpenShift's |
| Router | no | OpenShift's |
| Pod network | kindnet | kindnet, not OVN-Kubernetes |
| Cluster operators, the MCO among them | no | no |

AMCO reads objects that the operators own, such as `ControllerConfig` and `Infrastructure`. `cluster.sh` makes the types and one object of each by hand.
