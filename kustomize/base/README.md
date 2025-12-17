# Kubernetes Platform Architecture - Kustomize Base

This directory contains the base Kubernetes manifests that are customized per environment using Kustomize overlays.

## Structure

```
base/
├── kustomization.yaml
├── namespace.yaml
├── deployment.yaml
├── service.yaml
├── hpa.yaml
├── pdb.yaml
├── serviceaccount.yaml
├── configmap.yaml
└── networkpolicy.yaml
```

## Usage

```bash
# Preview manifests for dev
kustomize build overlays/dev

# Preview manifests for production
kustomize build overlays/production

# Apply to cluster
kustomize build overlays/production | kubectl apply -f -
```

