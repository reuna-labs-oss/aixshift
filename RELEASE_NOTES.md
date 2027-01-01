First developer preview. AIX 7.2 TL4 or later as a worker node, for OpenShift 4.20 and 5.0.

**Only for trying out.** It was tested with AIX 7.2 in an emulator, in a Kubernetes 1.36 cluster (kind) and with MicroShift 4.20. It has not been run in a full OpenShift cluster, on AIX 7.3 or on POWER hardware. Nothing is promised about upgrades to the next version.

## Files

| | |
|---|---|
| `aixshift-v0.1.0-node.tar.gz` | for the AIX system: both kubelets, containerd, node agent, TopoLVM, buildah, install scripts, licences |
| `aixshift-v0.1.0-cluster.tar.gz` | for the cluster: manifests, TopoLVM chart, scripts that make the credentials of a node |
| `aixshift-v0.1.0-amco-image.tar` | image of the operator for amd64, arm64, ppc64le and s390x, as an OCI archive |
| `SHA256SUMS` | check with `shasum -a 256 -c SHA256SUMS` |

Start with [Install](https://github.com/reuna-labs-oss/aixshift#install). What works and what does not is under [State](https://github.com/reuna-labs-oss/aixshift#state). The commits it was built from are in [components](https://github.com/reuna-labs-oss/aixshift/blob/v0.1.0/components).

## Known limits

- No pod network: `aix-host` pods use the network of the node, and pods in WPARs have none.
- CPU and memory limits only in WPARs; no isolation between `aix-host` pods.
- No terminal (`oc rsh`, `oc exec -t`).
- Logs of the node's services are not rotated.
- The operator image is not in a registry yet. Push the archive to one that your cluster can pull from.
- The TopoLVM charts released up to 17.4.0 do not work with AIX nodes. Use the one in the cluster archive.
