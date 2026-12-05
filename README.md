# WireGuard Image Creator

Uses `packer` to build a keyless WireGuard AMI.

```sh
packer build -var source_ami="$(bash scripts/resolve-base-ami.sh eu-west-1)" .
```

`source_ami` is the base image: the newest Amazon Linux 2023 arm64 AMI on the
**highest kernel line** (6.1 < 6.12 < 6.18, compared numerically), as resolved
by `scripts/resolve-base-ami.sh`. CI resolves it once and passes the same ID to
Packer. Local runs need AWS credentials Packer can read, e.g.
`eval "$(aws configure export-credentials --format env)"`.

No WireGuard keys are baked into the image. The AMI ships:

- `wireguard-tools` and `nftables`
- `/opt/wireguard/wg0.conf.template` — the server config template (NAT + TCP MSS
  clamping via a single `inet` nftables table)
- `/opt/wireguard/render-wg0.sh` — run by EC2 user-data at boot; fetches keys
  and settings from SSM Parameter Store, renders `/etc/wireguard/wg0.conf` and
  validates it

The renderer reads these parameters from the central region (`eu-west-1` by
default, override with `SSM_REGION`):

| Parameter                           | Type         | Purpose                                                     |
| ----------------------------------- | ------------ | ----------------------------------------------------------- |
| `/vpn-wireguard/SERVER_PRIVATE_KEY` | SecureString | Server WireGuard private key                                |
| `/vpn-wireguard/CLIENT_PEERS`       | String       | One peer per line: `<device-public-key>,<allowed-ip/32>`    |
| `/vpn-wireguard/MTU`                | String       | Tunnel MTU (optional, defaults to 1420)                     |

The `wg-quick@wg0` service is intentionally not enabled in the image; user-data
starts it after rendering succeeds (see the vpn-deploy repo). Because the image
holds no keys, key rotation only requires updating the SSM parameters and
recycling the instance — no AMI rebuild.

Packer creates a temporary security group that allows SSH only from the public
IP of wherever it is run (`temporary_security_group_source_public_ip`), and
deletes it after the build.

## CI (GitHub Actions)

The `packer.yml` workflow builds an AMI named `wireguard-server-YYYY-MM-DD-HHMM`
in `eu-west-1`, copies it to all VPN regions and updates
`/vpn-wireguard/WIREGUARD_IMAGE` in each. It runs:

- **weekly (Mondays), but only if needed.** A `check` job resolves the newest
  base AMI (highest kernel line first) and compares it with the `BaseAmiId` tag
  on the currently published image; it skips the build if they match. A new
  kernel line therefore triggers a rebuild, and the compatibility gate decides
  whether it is published. `wireguard-tools` comes
  from the AL2023 repository pinned to the base AMI's release, so a new
  WireGuard package arrives with the next base AMI.
- on a push to `main` that changes the image definition (`*.pkr.hcl`,
  `scripts/`, or the workflow itself);
- on demand from the Actions tab (**Run workflow**, optionally *force*).

### Compatibility gate

`scripts/test-image.sh` runs on the build instance *inside* the Packer build,
before the AMI is created, once after install and once after a reboot. It
renders a config with the real `render-wg0.sh` (using throwaway keys and a
stand-in for the aws CLI), brings `wg0` up and down so the `PostUp` nftables
rules are exercised against the new nftables, checks the kernel module,
sysctls and that `wg-quick@wg0` is not enabled, and verifies no private key
was baked in. If anything fails the build fails: no AMI is created, nothing is
copied and SSM keeps pointing at the last good image. The run's failure
notification is the signal to investigate.

What it does **not** prove: an end-to-end tunnel with a real client, or the
`vpn-deploy` user-data path. Run `vpn-deploy` against a new image once if you
change anything those depend on.

After publishing, the workflow prunes AMIs and snapshots older than the newest
two in each region (never the one SSM points at).

### AWS authentication (GitHub OIDC)

The workflow stores no AWS keys. It exchanges a GitHub OIDC token for
short-lived credentials on the `vpn-image-packer` role, defined in
[`iam/github-oidc-role.yaml`](iam/github-oidc-role.yaml). The role trusts only
pushes to `main` in this repository, and can only run the EC2 actions Packer
and the AMI copies need (in the workflow's regions) and write
`/vpn-wireguard/WIREGUARD_IMAGE`.

One-time setup:

1. Confirm the account's GitHub OIDC provider exists (it is shared with other
   repos, so the stack reuses it rather than creating it):

   ```sh
   aws iam get-open-id-connect-provider --open-id-connect-provider-arn \
     "arn:aws:iam::$(aws sts get-caller-identity --query Account --output text):oidc-provider/token.actions.githubusercontent.com"
   ```

   `ClientIDList` must include `sts.amazonaws.com`. If the provider is missing,
   create it with `aws iam create-open-id-connect-provider --url
   https://token.actions.githubusercontent.com --client-id-list
   sts.amazonaws.com`.

2. Deploy the role:

   ```sh
   aws cloudformation deploy \
     --template-file iam/github-oidc-role.yaml \
     --stack-name vpn-image-github-oidc \
     --capabilities CAPABILITY_NAMED_IAM \
     --region eu-west-1
   ```

3. Set the role ARN as a repository **variable** (not a secret):

   ```sh
   gh variable set AWS_ROLE_ARN -R eamonmason/vpn-image --body "$(aws cloudformation describe-stacks \
     --stack-name vpn-image-github-oidc --region eu-west-1 \
     --query "Stacks[0].Outputs[?OutputKey=='RoleArn'].OutputValue" --output text)"
   ```

4. After a `main` run succeeds with the role, delete the old
   `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` repository secrets and
   deactivate and delete the IAM user access keys they held.
