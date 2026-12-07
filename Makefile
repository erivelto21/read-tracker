-include .env
export KUBECONFIG=/home/eriv_filho/.kube/my-cluster-kubeconfig.yaml
export

# ── Image names ────────────────────────────────────────────────────────────────
API_IMAGE      = read-tracker:latest
CRAWLER_IMAGE  = read-tracker-crawler:latest
FRONT_IMAGE    = read-tracker-front:latest

API_REMOTE     = $(REGISTRY)/$(NAMESPACE)/$(API_IMAGE)
CRAWLER_REMOTE = $(REGISTRY)/$(NAMESPACE)/$(CRAWLER_IMAGE)
FRONT_REMOTE   = $(REGISTRY)/$(NAMESPACE)/$(FRONT_IMAGE)

# ── Cluster / Helm ─────────────────────────────────────────────────────────────
KIND_CLUSTER        = my-k8s-local-lab
API_HELM_CHART      = ./deploy/helm/api
FRONT_HELM_CHART    = ./deploy/helm/front
API_HELM_RELEASE    = read-tracker-api
FRONT_HELM_RELEASE  = read-tracker-front
HELM_NAMESPACE      = read-tracker
KUBE_CONTEXT        = kube-user@my-cluster

.PHONY: publish-all registry-login \
        build-api  load-api  push-api  \
        build-crawler load-crawler push-crawler \
        build-front load-front push-front \
        deploy-cluster helm-down \
        kind-apply down \
        tf-mongodbvm-apply tf-mongodbvm-destroy \
        tf-k8s-apply tf-k8s-destroy \
        tf-apply tf-destroy \
        tf-app-vm-apply tf-app-vm-destroy app-vm-deploy app-vm-mongo-restore \
        push-api-sha push-front-sha push-crawler-sha \
        use-context

# ── Publish all ────────────────────────────────────────────────────────────────
## publish-all: build and push all images to the remote registry
publish-all: push-api push-front

# ── Registry ───────────────────────────────────────────────────────────────────
## registry-login: authenticate against the container registry
registry-login:
	@echo "$(REGISTRY_PASSWORD)" | docker login $(REGISTRY) -u $(REGISTRY_USER) --password-stdin

# ── API ────────────────────────────────────────────────────────────────────────
## build-api: build the tracker API image
build-api:
	docker build -f deploy/docker/Dockerfile.api -t $(API_IMAGE) .

## load-api: load the API image into the local Kind cluster
load-api:
	kind load docker-image $(API_IMAGE) --name $(KIND_CLUSTER)

## push-api: build and push the API image to the remote registry
push-api: build-api registry-login
	docker tag $(API_IMAGE) $(API_REMOTE)
	docker push $(API_REMOTE)

# ── Crawler ────────────────────────────────────────────────────────────────────
## build-crawler: build the nightcrawler image
build-crawler:
	docker build -f deploy/docker/Dockerfile.crawler -t $(CRAWLER_IMAGE) .

## load-crawler: load the crawler image into the local Kind cluster
load-crawler:
	kind load docker-image $(CRAWLER_IMAGE) --name $(KIND_CLUSTER)

## push-crawler: build and push the crawler image to the remote registry
push-crawler: build-crawler registry-login
	docker tag $(CRAWLER_IMAGE) $(CRAWLER_REMOTE)
	docker push $(CRAWLER_REMOTE)

# ── Front ──────────────────────────────────────────────────────────────────────
## build-front: build the nginx front/proxy image
build-front:
	docker build -f deploy/docker/Dockerfile.front -t $(FRONT_IMAGE) .

## load-front: load the front image into the local Kind cluster
load-front:
	kind load docker-image $(FRONT_IMAGE) --name $(KIND_CLUSTER)

## push-front: build and push the front image to the remote registry
push-front: build-front registry-login
	docker tag $(FRONT_IMAGE) $(FRONT_REMOTE)
	docker push $(FRONT_REMOTE)

# ── Deploy ─────────────────────────────────────────────────────────────────────
## use-context: switch kubectl to the cloud cluster context
use-context:
	kubectl config use-context $(KUBE_CONTEXT)

## deploy-cluster: install / upgrade both Helm releases in the cluster
deploy-cluster: deploy-cluster-api deploy-cluster-front

## deploy-cluster-api: install / upgrade the API Helm release
deploy-cluster-api: use-context
	helm secrets upgrade --install $(API_HELM_RELEASE) $(API_HELM_CHART) \
		--namespace $(HELM_NAMESPACE) \
		--create-namespace \
		-f $(API_HELM_CHART)/values.secret.yaml

## deploy-cluster-front: install / upgrade the Front Helm release
deploy-cluster-front: use-context
	helm secrets upgrade --install $(FRONT_HELM_RELEASE) $(FRONT_HELM_CHART) \
		--namespace $(HELM_NAMESPACE) \
		--create-namespace \
		-f $(FRONT_HELM_CHART)/values.secret.yaml

## helm-down: uninstall both Helm releases from the cluster
helm-down: use-context
	helm uninstall $(API_HELM_RELEASE) --namespace $(HELM_NAMESPACE) || true
	helm uninstall $(FRONT_HELM_RELEASE) --namespace $(HELM_NAMESPACE) || true

# ── Terraform ─────────────────────────────────────────────────────────────────
MONGODBVM_TERRAFORM_DIR = ./deploy/terraform/mongodbvm
K8S_TERRAFORM_DIR       = ./deploy/terraform/k8s-cluster

## tf-mongodbvm-apply: provision the MongoDB VM on MGC (requires deploy/terraform/mongodbvm/terraform.tfvars)
tf-mongodbvm-apply:
	terraform -chdir=$(MONGODBVM_TERRAFORM_DIR) init -upgrade
	terraform -chdir=$(MONGODBVM_TERRAFORM_DIR) apply
	./scripts/mongodb-vm-restore.sh

## tf-mongodbvm-destroy: tear down the MongoDB VM on MGC
tf-mongodbvm-destroy:
	./scripts/mongodb-vm-dump.sh
	terraform -chdir=$(MONGODBVM_TERRAFORM_DIR) destroy

## tf-k8s-apply: provision the MGC Kubernetes cluster stack
tf-k8s-apply:
	terraform -chdir=$(K8S_TERRAFORM_DIR) init -upgrade
	terraform -chdir=$(K8S_TERRAFORM_DIR) apply

## tf-k8s-destroy: tear down the MGC Kubernetes cluster stack
tf-k8s-destroy:
	terraform -chdir=$(K8S_TERRAFORM_DIR) destroy

## tf-apply: provision the Kubernetes cluster first, then the MongoDB VM stack
tf-apply:
# 	$(MAKE) tf-k8s-apply
	$(MAKE) tf-mongodbvm-apply

## tf-destroy: tear down the MongoDB VM stack first, then the Kubernetes cluster
tf-destroy:
	$(MAKE) tf-mongodbvm-destroy
	$(MAKE) tf-k8s-destroy

# ── Application VM (single-VM production) ─────────────────────────────────────
APP_VM_TERRAFORM_DIR = ./deploy/terraform/app-vm
SHA                  = $(shell git rev-parse --short HEAD)

## tf-app-vm-apply: provision the application VM stack (requires deploy/terraform/app-vm/terraform.tfvars)
tf-app-vm-apply:
	terraform -chdir=$(APP_VM_TERRAFORM_DIR) init -upgrade
	terraform -chdir=$(APP_VM_TERRAFORM_DIR) apply

## tf-app-vm-destroy: tear down the application VM stack
tf-app-vm-destroy:
	terraform -chdir=$(APP_VM_TERRAFORM_DIR) destroy

## app-vm-deploy: deliver SOPS secrets over SSH and start the production workload
## Requires API_TAG, FRONT_TAG and CRAWLER_TAG exported (see README).
app-vm-deploy:
	@missing=""; \
	[ -n "$(API_TAG)" ] || missing="$$missing API_TAG"; \
	[ -n "$(FRONT_TAG)" ] || missing="$$missing FRONT_TAG"; \
	[ -n "$(CRAWLER_TAG)" ] || missing="$$missing CRAWLER_TAG"; \
	if [ -n "$$missing" ]; then \
	  printf 'ERROR: missing required image tags:%s\n\n' "$$missing" >&2; \
	  printf 'Export the short commit SHA of the revision you built, e.g.:\n\n' >&2; \
	  printf '  export API_TAG=$(SHA)\n' >&2; \
	  printf '  export FRONT_TAG=$(SHA)\n' >&2; \
	  printf '  export CRAWLER_TAG=$(SHA)\n\n' >&2; \
	  printf 'Build and push the images first: make push-api-sha push-front-sha push-crawler-sha\n' >&2; \
	  exit 1; \
	fi
	./scripts/app-vm-deploy.sh

## app-vm-mongo-restore: restore a MongoDB dump into the VM's MongoDB container
app-vm-mongo-restore:
	./scripts/app-vm-mongo-restore.sh

## push-api-sha: build and push the API image tagged with the short commit SHA
push-api-sha: build-api registry-login
	docker tag $(API_IMAGE) $(REGISTRY)/$(NAMESPACE)/read-tracker:$(SHA)
	docker push $(REGISTRY)/$(NAMESPACE)/read-tracker:$(SHA)
	@echo "Pushed $(REGISTRY)/$(NAMESPACE)/read-tracker:$(SHA) — set API_TAG=$(SHA)"

## push-front-sha: build and push the front image tagged with the short commit SHA
push-front-sha: build-front registry-login
	docker tag $(FRONT_IMAGE) $(REGISTRY)/$(NAMESPACE)/read-tracker-front:$(SHA)
	docker push $(REGISTRY)/$(NAMESPACE)/read-tracker-front:$(SHA)
	@echo "Pushed $(REGISTRY)/$(NAMESPACE)/read-tracker-front:$(SHA) — set FRONT_TAG=$(SHA)"

## push-crawler-sha: build and push the crawler image tagged with the short commit SHA
push-crawler-sha: build-crawler registry-login
	docker tag $(CRAWLER_IMAGE) $(REGISTRY)/$(NAMESPACE)/read-tracker-crawler:$(SHA)
	docker push $(REGISTRY)/$(NAMESPACE)/read-tracker-crawler:$(SHA)
	@echo "Pushed $(REGISTRY)/$(NAMESPACE)/read-tracker-crawler:$(SHA) — set CRAWLER_TAG=$(SHA)"

# ── Deprecated (raw kubectl manifests) ────────────────────────────────────────
# DEPRECATED: use deploy-cluster / helm-down instead
kind-apply:
	kubectl apply -f deploy/old-k8s/secrets/
	kubectl apply -f deploy/old-k8s/database/
	kubectl apply -f deploy/old-k8s/api/
	kubectl apply -f deploy/old-k8s/nginx/

# DEPRECATED: use helm-down instead
down:
	kubectl delete -f deploy/old-k8s/nginx/
	kubectl delete -f deploy/old-k8s/api/
	kubectl delete -f deploy/old-k8s/database/
	kubectl delete -f deploy/old-k8s/secrets/

# ── Tips ───────────────────────────────────────────────────────────────────────
# kubectl port-forward svc/nginx 8080:80