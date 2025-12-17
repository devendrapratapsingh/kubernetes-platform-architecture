# Security Layer Helm Chart

This chart deploys security components for the Kubernetes platform.

## Components
- OPA Gatekeeper
- Falco runtime security
- Network Policies
- Pod Security Standards

## Installation

```bash
helm install security-layer ./security-layer -n security-system --create-namespace
```

## Values

See `values.yaml` for configuration options.

