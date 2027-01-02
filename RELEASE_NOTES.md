Technology preview. AIX 7.2 TL4 or later as a worker node, for OpenShift 4.20 and 5.0.

**Only for trying out.** It was tested with AIX 7.2 in an emulator, in a Kubernetes 1.36 cluster (kind) and with MicroShift 4.20. It has not been run in a full OpenShift cluster, on AIX 7.3 or on POWER hardware. Nothing is promised about upgrades to the next version.

## Changes since v0.1.0

- **The node agent no longer gives up for good** when `oslevel -s` takes more than a minute at its start, which happened after a crash of the node. In v0.1.0 such a node stays Ready but takes no more configuration changes until the agent is restarted by hand.
- The admission policy for AIX Pods looks only at Pods that concern AIX.
- Libraries of the operator, the service gateway and the node agent were updated, because of known vulnerabilities in `golang.org/x/net`, `grpc` and `go-openapi/swag`. The CSI registrar is 2.18.1.

The kubelets, containerd, TopoLVM and buildah are built from the same commits as in v0.1.0.

## Files

| | |
|---|---|
| `aixshift-v0.1.1-node.tar.gz` | for the AIX system: both kubelets, containerd, node agent, TopoLVM, buildah, install scripts, licences |
| `aixshift-v0.1.1-cluster.tar.gz` | for the cluster: manifests, TopoLVM chart, scripts that make the credentials of a node |
| `aixshift-v0.1.1-amco-image.tar` | image of the operator for amd64, arm64, ppc64le and s390x, as an OCI archive |
| `SHA256SUMS` | check with `shasum -a 256 -c SHA256SUMS` |

Start with [Install](https://github.com/reuna-labs-oss/aixshift#install). What works and what does not is under [State](https://github.com/reuna-labs-oss/aixshift#state). The commits it was built from are in [components](https://github.com/reuna-labs-oss/aixshift/blob/v0.1.1/components).

## Known limits

- No pod network: `aix-host` pods use the network of the node, and pods in WPARs have none.
- CPU and memory limits only in WPARs; no isolation between `aix-host` pods.
- No terminal (`oc rsh`, `oc exec -t`).
- Logs of the node's services are not rotated.
- The operator image is not in a registry yet. Push the archive to one that your cluster can pull from.
- The TopoLVM charts released up to 17.4.0 do not work with AIX nodes. Use the one in the cluster archive.
- The kubelets, containerd and TopoLVM use the library versions of their upstream branches. `govulncheck` reports known vulnerabilities in some of these, mostly in `golang.org/x/net`, `grpc` and OpenTelemetry. They will be updated when upstream does it.
