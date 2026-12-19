# Plan: Productionize A2A Agent Registry on GCP

## TL;DR
Move the FastAPI A2A registry from Render/in-memory to **GCP Cloud Run + Firestore**, managed by **Terraform**. Add a reusable **agent-runtime Terraform module** and an **example LLM-backed agent template** that self-registers (with IAM ID-token auth) and heartbeats. Provide **templated onboarding scripts** so anyone can deploy an agent and get it registered with one command.

## Key research findings (python-a2a 0.5.10)
- Registry state API confirmed: `AgentRegistry.agents` (dict keyed by URL), `.last_seen`, `register_agent(card)`, `unregister_agent(url)`, `get_agent(url)`, `get_all_agents()`.
- Client helper `python_a2a.discovery.DiscoveryClient`: `add_registry(url)`, `register()` (POST `/registry/register`, requires HTTP 200), `heartbeat()` (POST `/registry/heartbeat`), `unregister()` (POST `/registry/unregister`), `start_heartbeat(interval)`. Registry compatibility fixes are implemented: registration returns 200 and the unregister endpoint exists.
- `AgentCard` required: name, description, url, version; skills as list of dicts (id/name/description/tags/examples) OK.
- python-a2a servers are **Flask (WSGI)**; production serving = `create_flask_app(agent)` + gunicorn, port from `$PORT`.
- Library default heartbeat 60s > registry's 30s prune → make timeout env-configurable (default 90s) and template heartbeats every 15s.
- IAM-locked Cloud Run: callers must send `Authorization: Bearer <ID token>`; agents use Google ADC (metadata server); humans use `gcloud auth print-identity-token`.

## GCP service choices (rationale)
- **Registry: Cloud Run** (serverless FastAPI, scale-to-zero, per-request IAM) over GKE (overkill) / Cloud Functions (no long-lived cleanup task, cold starts).
- **State: Firestore native** (chosen) — serverless, multi-instance safe, survives redeploys; no VPC connector needed (vs Memorystore).
- **Agent runtime: Cloud Run** per agent (URL immediately usable, custom domain optional) — this is the "get a URL and register it" story.
- **Images: Artifact Registry**; **builds: Cloud Build**; **LLM key: Secret Manager**; **IaC state: GCS**.

## Architecture
```
[Agent dev] --gcloud/terraform--> Cloud Build --> Artifact Registry
      |                                              |
      v                                              v
Cloud Run: example-llm-agent --register/heartbeat (ID token)--> Cloud Run: a2a-registry --> Firestore
      ^                                                                ^
      └──────── A2A calls (POST /) by other agents/humans ─────────────┘
```

## Steps

### Phase 1 — Registry productionization (code)
1. New `registry_store.py`: `RegistryStore` interface (`register`, `unregister`, `get`, `list`, `heartbeat`, `prune_stale`) with `InMemoryStore` (default, local dev/tests) and `FirestoreStore` (collection `agents`, doc id = agent URL, field `last_seen` + card dict; selected via `REGISTRY_BACKEND=firestore`).
2. Update `registry_server.py` (implemented):
   - Use the store abstraction, keeping `python_a2a` `AgentCard` models.
   - `POST /registry/register` → return **200** (was 201).
   - Add `POST /registry/unregister` (body `{"url"}`).
   - Lazy stale filtering in `GET /registry/agents` and `GET /registry/agents/{url}` (multi-instance safe) + keep periodic cleanup task (`HEARTBEAT_TIMEOUT_SECONDS`, default 90).
   - Port/host from env (`PORT` default 8000).
3. Root `Dockerfile` (implemented): python:3.11-slim, install via pip from `pyproject.toml`, run `gunicorn -k uvicorn.workers.UvicornWorker -b 0.0.0.0:$PORT registry_server:app`.

### Phase 2 — Terraform IaC (`infra/`)
4. Root config (implemented and validated): providers, project/region/image variables, outputs (`registry_url`, `agent_url`); Terraform-managed APIs; Artifact Registry; Firestore native DB.
5. Module `modules/registry-service` (implemented and validated): dedicated service account with `roles/datastore.user`, Cloud Run v2 service, Firestore environment configuration, and no public invoker grant (IAM-locked).
6. Module `modules/agent-service` (reusable per agent): SA, Secret Manager accessor, public-by-default Cloud Run service, env wiring (`REGISTRY_URL`, `PUBLIC_URL`, secret refs), `run.invoker` grant on the registry.

### Phase 3 — Example LLM agent (`agents/example-llm-agent/`)
7. `agent.py`: `A2AServer` subclass → OpenAI call, served via `create_flask_app(agent)` + gunicorn on `$PORT`.
8. `registry_client.py`: authed register/heartbeat/unregister wrapper (ID token via `google.auth`, audience = registry URL), 15s heartbeat thread, graceful unregister on SIGTERM.

### Phase 4 — Onboarding scripts (`scripts/`)
9. `bootstrap.sh` (APIs + Terraform state bucket), `deploy-registry.sh`, `deploy-agent.sh <agent-dir>` (build → deploy → print URL; agent self-registers on boot), `register-agent.sh <url>` (register externally hosted agents with human ID token), `test-e2e.sh`.

### Phase 5 — Docs & verification
10. `docs/DEPLOY.md`, `docs/ONBOARDING.md`, README.md update.

## Relevant files
- `registry_server.py` — store swap, 200-on-register, `/registry/unregister` endpoint, env config.
- `registry_store.py` (new) — `InMemoryStore` / `FirestoreStore`.
- `Dockerfile` (new, root) — registry container.
- `pyproject.toml` — add `gunicorn`, `google-cloud-firestore`.
- `infra/` — Terraform root and `modules/registry-service` implemented; `modules/agent-service` remains pending.
- `agents/example-llm-agent/` (new) — `agent.py`, `registry_client.py`, `Dockerfile`, `requirements.txt`, `README.md`.
- `scripts/` (new) — 5 scripts.
- `tests/test_registry_store.py` (new); `tests/test_health.sh` kept.
- `docs/DEPLOY.md`, `docs/ONBOARDING.md`, `README.md`.

## Verification
1. Local: `uv run pytest tests/`; `uv run uvicorn registry_server:app`; `bash tests/test_health.sh` → 200 healthy.
2. IaC: `terraform fmt -check -recursive`, `terraform validate`, and `terraform plan` passed for the current root and registry-service module. The plan reports 13 resources to add and was not applied. Build and push the configured registry image before applying.
3. Deploy: health with ID token → 200; without → 403.
4. Onboarding: `deploy-agent.sh` → agent appears in `/registry/agents`; `A2AClient().ask()` round-trip.
5. Resilience: stop agent → pruned; redeploy registry → agent persists.

## Decisions
- Terraform, Firestore, LLM-backed agent (OpenAI), IAM-locked registry (with human token for external registrants), registry services public by default.
- Register returns 200 (was 201) for `DiscoveryClient` compatibility; timeout 90s; single region.
- Out of scope: custom domain/LB, CI/CD, multi-region, Workload Identity Federation.

## Development sequence
1. Phase 1 + Phase 2 in parallel, then Phase 3, then Phase 4, then Phase 5.

## Dependencies / impact on existing code
- `registry_server.py` (store swap + endpoints), `pyproject.toml` (deps), `tests/` (new test file only).
- Everything else is additive (new files/folders) — no breaking changes to current Render usage.

## Remaining risks / gotchas
- The default registry image URI is `us-central1-docker.pkg.dev/gen-lang-client-0821611007/agent-registry/registry:latest`; build and push that image (or set `registry_image`) before applying Terraform.
- The Cloud Run service accepts ingress at the network layer but has no public `run.invoker` binding; callers require IAM authorization. Agent service invoker grants and human registration scripts remain to be implemented.
- Terraform plan currently includes the shared APIs, Artifact Registry repository, and Firestore database as creates because those resources are not yet represented in Terraform state.
- Default heartbeat 60s exceeds the configured local prune interval; the registry timeout is configurable and set to 90s for Cloud Run. The agent template should heartbeat every 15s.
- `AgentCard` skills must be lists of dicts with id/name/description/tags/examples fields.

## Open questions
1. Signature of `A2AClient().ask()` — confirm exact signature for the e2e test snippet.
2. Should the example LLM agent use OpenAI env var `OPENAI_API_KEY` alone or also chat model env?
3. Registry-to-Firestore read/write consistency level for list + keyword search.

## Task checklist
- [x] python-a2a discovery/state API + AgentCard field list researched.
- [x] Implement registry store (InMemory/Firestore) + tests.
- [x] Implement Terraform root and `modules/registry-service` (fmt, validate, and plan passed; plan not applied).
- [ ] Implement reusable `modules/agent-service`.
- [ ] Implement example LLM agent template at `agents/`.
- [ ] Implement startup/deploy scripts.
- [ ] Implement docs (DEPLOY, ONBOARDING, README).
