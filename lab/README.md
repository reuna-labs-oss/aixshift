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

## In Google Cloud instead

`online.sh` runs the AIX machine on a small Debian 13 virtual machine, and `gke.sh` puts AMCO into a GKE cluster in the same network. Nothing of AIX runs on your computer then. An `e2-medium` with a standard disk was enough to join and for one Pod at a time, but it is slow: AIX took six minutes to start, a container in `aix-host` one to three. A Pod in a WPAR was not up after 15, when the kubelet gave up; `test.sh` ends with that failure there.

```console
$ export NODE=aixprod01 ALLOW=10.0.0.0/20        # the name of the VM; the range of the nodes and the API server
$ ./online.sh setup me@VM-ADDRESS                # then copy hdisk0.qcow2 and spare1.qcow2 to ~/aix-vm there
$ ./online.sh up me@VM-ADDRESS
$ echo gke >~/.cache/aixshift-lab/cluster        # and a kubeconfig of the cluster beside it, as `kubeconfig`
$ export NODE_IP=10.0.0.15                       # the internal address of the VM
$ ./gke.sh up && ./node.sh join && KEEP=1 ./test.sh
$ ./node.sh leave; ./gke.sh down; ./online.sh down me@VM-ADDRESS
```

- The Node must have the name of the VM, and its internal address. Google's controllers know a node by these: they approve its serving certificate, and keep the Node while it is not ready.
- The VM needs the network tag of the cluster's nodes, so that the firewall lets Pods reach it. It needs no service account.
- `setup` lets AIX connect to `ALLOW` only, not to the internet or the metadata server.
- The cluster needs OpenShift's custom resource definitions and a `ControllerConfig`, `Image` and `Infrastructure` object. `gke.sh` does not make them, and changes no object that it finds.
- There is no TopoLVM there, no Route and no SCC.
- Make the VM's disk from your own AIX installation, and never make a public image of it.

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
