# read-tracker

A monorepo for tracking reading progress and fetching new chapters.

## TODO

- [ ] Create a dns serve.
- [ ] Separe each "resource" in a terraform's folder.
- [ ] Create a terraform for the kubernets.
- [ ] Create the GitLab as a Kubernetes resource.
- [ ] Structure a pipeline for each workload.
- [x] Implement the crawler.
- [x] Transform Chapter *int into float64 at tracker.
- [x] Includes the field "selector" string in the titles.
- [x] Transform the name in the link value, to make easily the access.
- [ ] Implements the integration with discord.
- [x] Create test, readme, etc for crawler.

### Closed by decision

- **Handle duplicated code between submodules** — the remaining duplication is
  ~42 lines of boilerplate (`requireEnv`, the Mongo connect/ping/disconnect
  block) between two independently versioned modules. Sharing it would need a
  third module and a `replace` that stops the tracker from building on its own,
  which is the point of it being a submodule. Left as is.
- **Transform crawler in a submodule** — dropped. The crawler lives in this
  repository as a plain directory; a separate submodule added a pin to maintain
  without buying isolation.

## Workloads

| Workload | Path | Description |
|---|---|---|
| **tracker** (API) | `tracker/` | Git submodule — Go REST API that saves and retrieves reading progress |
| **nightcrawler** | `nightcrawler/` | Git submodule — Go crawler that fetches newly released chapters |
| **front** | `front/` | Git submodule — frontend UI application |

## Project Structure

```
read-tracker/
├── tracker/           # Go API source
├── nightcrawler/      # Go crawler source
├── front/             # Frontend UI application
├── deploy/            # All deployment artifacts
│   ├── docker/        # Dockerfiles for every workload
│   │   ├── Dockerfile.api
│   │   ├── Dockerfile.crawler
│   │   └── Dockerfile.front
│   ├── helm/          # Helm chart(s)
│   ├── compose/       # Single-VM production deployment (Docker Compose + systemd units)
│   ├── old-k8s/       # Legacy kubectl manifests (deprecated)
│   └── terraform/     # Terraform stacks for MGC infrastructure
│       ├── app-vm/       # Single application VM (production)
│       ├── k8s-cluster/
│       └── mongodbvm/
├── openspec/          # Architecture specs and change 
```

## Makefile Targets

## Cloning

Clone the meta-repository together with its workload submodules:

```bash
git clone --recurse-submodules <repo-url>
```

If you already cloned it without submodules:

```bash
git submodule update --init --recursive
```

### API

| Target | Description |
|---|---|
| `make build-api` | Build the `read-tracker-api` Docker image |
| `make load-api` | Load the image into the local Kind cluster |
| `make push-api` | Build and push the image to the remote registry |

### Crawler

| Target | Description |
|---|---|
| `make build-crawler` | Build the `read-tracker-crawler` Docker image |
| `make load-crawler` | Load the image into the local Kind cluster |
| `make push-crawler` | Build and push the image to the remote registry |

### Front

| Target | Description |
|---|---|
| `make build-front` | Build the `read-tracker-front` Docker image |
| `make load-front` | Load the image into the local Kind cluster |
| `make push-front` | Build and push the image to the remote registry |

### Cluster

| Target | Description |
|---|---|
| `make registry-login` | Authenticate against the container registry |
| `make deploy-cluster` | Install / upgrade the Helm release in the cluster |
| `make helm-down` | Uninstall the Helm release from the cluster |

### Terraform

| Target | Description |
|---|---|
| `make tf-mongodbvm-apply` | Provision the MongoDB VM Terraform stack |
| `make tf-mongodbvm-destroy` | Back up and tear down the MongoDB VM Terraform stack |
| `make tf-k8s-apply` | Provision the MGC Kubernetes cluster Terraform stack |
| `make tf-k8s-destroy` | Tear down the MGC Kubernetes cluster Terraform stack |
| `make tf-apply` | Provision both Terraform stacks in dependency order (`k8s` then `mongodbvm`) |
| `make tf-destroy` | Tear down both Terraform stacks in dependency order (`mongodbvm` then `k8s`) |
| `make tf-app-vm-apply` | Provision the single application VM stack (production) |
| `make tf-app-vm-destroy` | Tear down the single application VM stack |
| `make app-vm-deploy` | Deliver secrets over SSH and start the production Compose workload |
| `make app-vm-mongo-restore` | Restore a MongoDB dump into the VM's MongoDB container |
| `make push-api-sha` | Build and push the API image tagged with the short commit SHA |
| `make push-front-sha` | Build and push the front image tagged with the short commit SHA |
| `make push-crawler-sha` | Build and push the crawler image tagged with the short commit SHA |

## Single-VM Production Deployment

Production runs the front, API, MongoDB, and nightcrawler workloads on a single
Magalu Cloud VM using Docker Compose, instead of the managed Kubernetes cluster.
This path is **additive**: the Helm charts, `deploy/terraform/k8s-cluster/`, and
`deploy/terraform/mongodbvm/` remain valid and unmodified, so the migration is
reversible until the cluster is switched off.

Only the frontend nginx publishes a port. The API and MongoDB are reachable only
over the internal Compose network. The nightcrawler is a one-shot job started by
a systemd timer, not a long-running service.

### Prerequisites

- Magalu Cloud API key and an SSH key registered in MGC
- `terraform`, `docker`, `sops`, and the `age` key used by `.sops.yaml`
- A populated `deploy/terraform/app-vm/terraform.tfvars` (see `terraform.tfvars.example`)

### Deploy

```bash
# 1. Provision the VM (no secret is required at this phase)
make tf-app-vm-apply

# 2. Build and push images tagged with the current commit SHA
make push-api-sha
make push-front-sha
make push-crawler-sha

# 3. Create and encrypt the secret file
cp deploy/compose/.env.secret.example.yaml deploy/compose/.env.secret.yaml
sops deploy/compose/.env.secret.yaml

# 4. Export the image tags, then deploy
export API_TAG=$(git rev-parse --short HEAD)
export FRONT_TAG=$(git rev-parse --short HEAD)
export CRAWLER_TAG=$(git rev-parse --short HEAD)
make app-vm-deploy
```

#### Why the image tags must be exported

`make app-vm-deploy` reads `API_TAG`, `FRONT_TAG` and `CRAWLER_TAG` **from the
environment**, not from a file. This is deliberate:

- **The tag must match what you just built.** `make push-*-sha` tags the images
  with `git rev-parse --short HEAD`. Exporting the same expression guarantees the
  deployed tag is the one that was published. A value baked into a file would
  drift the first time someone forgot to edit it.
- **`latest` is rejected.** A floating tag lets a `docker pull` change what
  production runs without a commit. Both the Makefile and the deploy script fail
  on an empty or `latest` tag.
- **It is the only thing that changes between deploys.** Registry, database name
  and port are stable; the tags are not, so they are made explicit at the command
  line.

The Makefile fails before touching the VM when any of the three is missing:

```
$ make app-vm-deploy
ERROR: missing required image tags: API_TAG FRONT_TAG CRAWLER_TAG
```

> `deploy/compose/.env.example` lists the three tag keys for documentation only.
> The script does not read that file — only `DB_NAME`, `API_PORT`, `REGISTRY`,
> `REGISTRY_NAMESPACE` and `MONGO_ROOT_USER` fall back to it. Tags always come
> from the environment.

The secret file must carry the Discord credentials (`DISCORD_WEBHOOK_URL` and
`DISCORD_USER_ID`) in addition to the MongoDB and registry values; the deploy
fails fast if either is missing.

### Nightcrawler schedule

The crawler is a one-shot job. `scripts/app-vm-deploy.sh` installs
`deploy/compose/nightcrawler.service` and `nightcrawler.timer` into
`/etc/systemd/system/` and enables the timer, which runs the crawl daily at
18:00 `America/Sao_Paulo`. `Persistent=true` runs a missed crawl once on the next
boot instead of skipping the window.

The Compose service sits behind the `crawler` profile, so `up -d` leaves it alone;
the timer starts it with `docker compose run --rm crawler`.

```bash
# inspect the schedule and the last runs
systemctl list-timers nightcrawler.timer
journalctl -u nightcrawler.service -n 50

# run one crawl on demand
sudo systemctl start nightcrawler.service
```

Run a crawl on demand and read its output without opening an interactive shell:

```bash
ssh ubuntu@<vm-ip> 'sudo systemctl start nightcrawler.service'
ssh ubuntu@<vm-ip> 'journalctl -u nightcrawler.service -n 50 -o cat'
```

A run that finds nothing to crawl logs `crawlable titles found` with `count=0`
and exits successfully — an empty `titles` collection is not an error. To check
whether there is anything to crawl:

```bash
ssh ubuntu@<vm-ip> "cd /srv/read-tracker/compose && \
  docker compose -f docker-compose.prod.yml exec -T mongodb \
  mongosh --quiet -u root -p \"\$MONGO_INITDB_ROOT_PASSWORD\" --authenticationDatabase admin \
  --eval 'print(db.getSiblingDB(\"read_tracker\").titles.countDocuments({}))'"
```

### Restore MongoDB data

```bash
make app-vm-mongo-restore
# or: ./scripts/app-vm-mongo-restore.sh /path/to/archive.gz
```

The restore runs `mongorestore` inside the MongoDB container via `docker exec`, so
port `27017` is never published on the host or opened in the security group.

### Known gaps

- **TLS is not configured.** Production serves HTTP with Basic Auth, matching the
  previous cluster deployment. Credentials are transmitted base64-encoded, not
  encrypted. TLS is a deliberate follow-up.
- **No scheduled MongoDB backups.** The single VM is a total single point of
  failure; a host failure loses all data.

## Local Development

Start the database dependency:

```bash
docker compose up -d
```

Run the API locally:

```bash
make -C tracker run
```

Run the API tests:

```bash
make -C tracker test
```

## Helm Charts

The project has two Helm charts, one per workload:

- `deploy/helm/api` — backend API and its MongoDB (`read-tracker-api` release)
- `deploy/helm/front` — frontend nginx reverse proxy (`read-tracker-front` release)

Secret values are encrypted with [SOPS](https://github.com/getsops/sops) + [age](https://github.com/FiloSottile/age) in `deploy/helm/<chart>/values.secret.yaml`. These files are gitignored (never tracked) and delivered to CI via the `values_file_b64` secret.

### Prerequisites

Install the required tools once:

```bash
# age — encryption key management
sudo apt install age          # Debian/Ubuntu
brew install age              # macOS

# sops — encrypts/decrypts structured files
# Download from https://github.com/getsops/sops/releases
# or: brew install sops

# helm-secrets — decrypts secrets transparently during helm deploy
helm plugin install https://github.com/jkroepke/helm-secrets
```

### First-time setup

Generate your age key pair and store it at the SOPS default path:

```bash
mkdir -p ~/.config/sops/age
age-keygen -o ~/.config/sops/age/keys.txt
# Public key is printed to stdout — keep it, you'll need it if rotating keys
```

> ⚠️ Back up `~/.config/sops/age/keys.txt` in a password manager. If you lose it, encrypted secrets are unrecoverable.

### Working with secrets

**Edit secrets** (opens decrypted in `$EDITOR`, saves re-encrypted):

```bash
sops deploy/helm/api/values.secret.yaml        # API secrets (MongoDB URI, DB name)
sops deploy/helm/front/values.secret.yaml      # Front secrets (nginx htpasswd)
```

**View decrypted content without editing:**

```bash
sops --decrypt deploy/helm/api/values.secret.yaml
sops --decrypt deploy/helm/front/values.secret.yaml
```

**Encrypt a new `*.secret.yaml` file from scratch:**

```bash
sops --encrypt --in-place path/to/new.secret.yaml
```

> Never manually decrypt → edit → re-encrypt. Always use `sops <file>` to edit in place.

### Deploying

`make deploy-cluster` uses `helm secrets upgrade` under the hood — it decrypts `values.secret.yaml` transparently at deploy time. No manual step required as long as your age key is present at `~/.config/sops/age/keys.txt`.

```bash
make deploy-cluster
```

### CI/CD

Inject the age private key as a secret (e.g., `AGE_PRIVATE_KEY` in GitHub Actions) and write it to the expected path before deploying:

```yaml
- name: Set up age key
  run: |
    mkdir -p ~/.config/sops/age
    echo "${{ secrets.AGE_PRIVATE_KEY }}" > ~/.config/sops/age/keys.txt
    chmod 600 ~/.config/sops/age/keys.txt
```
