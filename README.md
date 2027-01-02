# AIXShift

AIX machines as worker nodes of an OpenShift cluster: AIX programs in containers, scheduled, configured and watched like the Linux ones. This repository holds the releases, says which versions of the parts belong together, and tests them together.

> **Technology preview.** AIX nodes have run in a Kubernetes 1.36 cluster, in a GKE cluster, and with MicroShift 4.20, which has OpenShift's API server. They have not run in a full OpenShift cluster, on AIX 7.3, or on POWER hardware: everything was done with AIX 7.2 in an emulator. Do not use it for anything that matters. See [what was tested and what is missing](#state).

## Parts

| Part | Repository | Branch |
|---|---|---|
| Kubelet, for OpenShift 5.0 (Kubernetes 1.36) | [kubernetes-aix](https://github.com/reuna-labs-oss/kubernetes-aix/tree/aix-port-5.0-secctx) | `aix-port-5.0-secctx` |
| Kubelet, for OpenShift 4.20 (Kubernetes 1.33) | [kubernetes-aix](https://github.com/reuna-labs-oss/kubernetes-aix/tree/aix-port-4.20) | `aix-port-4.20` |
| Container runtime. Runs a container in a workload partition (WPAR) or directly on the host | [containerd-aix](https://github.com/reuna-labs-oss/containerd-aix) | `aix-host-mode` |
| Operator (AMCO) and node agent: joining, configuration, certificates, admission rules, access to Services | [aix-machine-config-operator](https://github.com/reuna-labs-oss/aix-machine-config-operator) | `byoh-onboarding` |
| Storage: volumes from AIX volume groups | [topolvm-aix](https://github.com/reuna-labs-oss/topolvm-aix) | `main` |
| Building images on AIX | [buildah-aix](https://github.com/reuna-labs-oss/buildah-aix) | `main` |

The exact commits of a release are in [components](components).

Related, but not in the releases: [trivy-aix](https://github.com/reuna-labs-oss/trivy-aix) (a vulnerability scanner), [solo5-aix-wpar](https://github.com/reuna-labs-oss/solo5-aix-wpar) (unikernels in WPARs) and [machine-config-operator-aix](https://github.com/reuna-labs-oss/machine-config-operator-aix) (an earlier way to configure the nodes, with a patched MCO; AMCO replaces it).

## Install

You need a cluster, an AIX 7.2 TL4 or later system with root access and about 8 GB of free space in `rootvg`, and its address reachable from the cluster's nodes.

1. Download the files of the [latest release](https://github.com/reuna-labs-oss/aixshift/releases) and check them with `shasum -a 256 -c SHA256SUMS`.
   - `…-cluster.tar.gz`: the manifests of the operator, and scripts for the administrator of the cluster
   - `…-node.tar.gz`: everything for the AIX system
   - `…-amco-image.tar`: the image of the operator, for amd64, arm64, ppc64le and s390x
2. Put the image into a registry that the cluster can pull from, and its name into the manifests:

   ```console
   $ tar -xzf aixshift-v0.1.1-cluster.tar.gz && mv aixshift-v0.1.1-cluster cluster
   $ cluster/image.sh push aixshift-v0.1.1-amco-image.tar registry.example.com/me/amco:v0.1.1
   $ sed -i 's|ghcr.io/reuna-labs-oss/aix-machine-config-operator:v0.1.1|registry.example.com/me/amco:v0.1.1|' cluster/manifests/*.yaml
   $ oc apply -f cluster/manifests/00-namespace.yaml -f cluster/manifests/01-crd.yaml
   $ oc apply -f cluster/manifests/
   ```

3. Follow [Joining AIX nodes](https://github.com/reuna-labs-oss/aix-machine-config-operator/blob/byoh-onboarding/docs/joining-aix-nodes.md) from step 2. All the files that it names are in the two archives. Take `kubelet-4.20` or `kubelet-5.0`, whichever your cluster is.
4. For storage, follow [TopoLVM on AIX nodes](https://github.com/reuna-labs-oss/topolvm-aix/blob/main/docs/aix.md#install).

## State

Each release is installed from its own archives on AIX 7.2 TL4 in an emulator, and passes the same checks in two clusters:

| | 5.0 kubelet | 4.20 kubelet |
|---|---|---|
| Cluster | kind, Kubernetes 1.36 | MicroShift 4.20 built from OKD |
| Joining, with certificates approved by AMCO | tested | tested |
| Deployments, ConfigMaps, probes, logs, `exec`, `cp`, `port-forward`, metrics | tested | tested |
| Services from and to AIX, cluster DNS | tested | tested, with OpenShift's DNS and service CA |
| SCC admission, Routes | not there | tested |
| `KubeletConfig` rollout with drain and restart | tested | tested |
| TopoLVM volumes: create, reuse, grow, delete | tested | tested |
| Pod in a WPAR, with limits | tested | tested |
| Reboot of the node | tested | tested |

Development versions also joined a GKE cluster, from a small cloud VM: [what worked there](https://github.com/reuna-labs-oss/aix-machine-config-operator/blob/byoh-onboarding/docs/openshift-compatibility.md). A Pod in a WPAR did not start on it in 15 minutes.

Never tested: a full OpenShift cluster with its operators, OVN-Kubernetes, monitoring and internal registry; AIX 7.3; POWER hardware; more than one AIX node; load.

What you will miss first:

- Pods have no network of their own. An `aix-host` pod uses the network of the node, so two of them cannot use the same port. A pod in a WPAR has no network at all.
- CPU and memory limits work only in WPARs, and a WPAR needs a minute or more to start in the emulator.
- `aix-host` pods are not isolated from each other.
- No terminal: `oc rsh` and `oc exec -t` are refused.
- Logs of the node's services are not rotated.
- No snapshots, and no file system but JFS2.

The details are in [OpenShift compatibility](https://github.com/reuna-labs-oss/aix-machine-config-operator/blob/byoh-onboarding/docs/openshift-compatibility.md) and [TopoLVM on AIX nodes](https://github.com/reuna-labs-oss/topolvm-aix/blob/main/docs/aix.md).

## Build and test

```console
$ ./build.sh              # everything in components, from the sources on GitHub, into dist/
$ ./check.sh source       # build, vet and test each part
$ ./check.sh join 4.20    # install dist/ on AIX in an emulator and test it in a cluster
$ ./check.sh join 5.0
$ ./check.sh              # all of these
```

You need Go, git, and Docker with buildx. The joins also need an AIX machine in QEMU, which you have to make once, with your own AIX media: see [lab/README.md](lab/README.md). With `CLEAN=1`, 10 GB of free disk are enough.

To change a part, commit it in its repository and change its line in `components`.

## Help

Open an issue here, whichever part it is about. We would especially like to hear from anyone who runs this on POWER hardware or AIX 7.3.

AIXShift is not a product of IBM or Red Hat, and neither supports it. AIX, POWER and OpenShift are trademarks of their owners. The scripts here are under the Apache License 2.0; the parts have their own licences, which are in the archives.
