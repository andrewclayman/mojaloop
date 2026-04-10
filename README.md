# Mojaloop World

This repo is an evaluation platform for testing how well AI agents debug real distributed system failures.

The idea: take a real software platform (Mojaloop — Mojaloop Foundation's open source real-time interoperable payments / mobile money switch — the platform used by central banks and financial inclusion initiatives for cross-DFSP money movement), bundle the upstream `docker-compose` deployment into a single privileged container, then write "tasks" that modify the system. An agent gets dropped in with a vague symptom description (e.g. "Quote requests are timing out") and has to find and fix the issues. A grader checks whether the agent actually fixed things by checking docker compose status, making HTTP requests, and querying services.

If you're here, you're probably about to start writing tasks. This README will walk you through everything you need to understand before you do.

## Orientation: what's in this repo

The directory you care about is **world/**. This is where the evaluation infrastructure lives:

```
world/
├── Dockerfile                  # Builds the mojaloop-world:0.0.1 image (Ubuntu + Docker CE + supervisord)
├── supervisord.conf            # Tier-1 supervisord (agent-accessible)
├── supervisord-infra.conf      # Hidden tier-3 supervisord — runs dockerd
├── configs/                    # The full upstream docker-compose deployment
│   ├── docker-compose.yml      # All 32 services
│   ├── .env                    # Default environment variables
│   └── ... (compose-referenced volumes, configs, init scripts)
└── scripts/
    └── entrypoint.sh           # Boots dockerd → docker compose up

tasks/                          # Task definitions — one directory per task
└── <task-name>/
    ├── Dockerfile              # Always: FROM mojaloop-world:0.0.1
    ├── task.yaml               # Agent-facing prompt + metadata
    ├── setup.sh                # Bug planting + environment setup
    ├── solution.sh             # Reference fix (must score 1.0)
    └── grader.py               # Behavioral checks
```

## How the container works

This world uses a **Docker-in-Docker (DinD)** pattern. A single privileged container runs `dockerd` which then runs the upstream `docker-compose.yml` deployment. This is necessary because Mojaloop's deployment is polyglot — bundling all the binaries into a single container would mean installing 5–10 different language runtimes.

**Infrastructure layer** (hidden from the agent — `supervisord-infra.conf`, chmod 0700):
- `dockerd` itself, with `/var/lib/docker` as a volume
- The supervisord config that runs `dockerd`

**Application layer** (visible to the agent — uses `sudo docker compose`):
- All **32 services** from the upstream Mojaloop deployment
- Working directory: `/opt/world`
- Tech stack: Node.js mojaloop services, Kafka, MySQL, MongoDB, Redis, RabbitMQ, MinIO
- Main services include: central-ledger, central-handler-position-batch, ml-api-adapter, quoting-service, account-lookup-service, central-settlement, payerfsp-sdk, payeefsp-sdk

**Infrastructure components running inside docker compose** (these are part of the platform, not hidden):
- MySQL x2 (central-ledger + ALS)
- MongoDB (objstore)
- Kafka (Bitnami)
- RabbitMQ
- MinIO
- 7x Redis (per-DFSP)

The agent's account is `model` (uid 1000) and has `sudo docker` plus `sudo supervisorctl`, but cannot read the infrastructure supervisord config or the host docker daemon config.

## What is a task

A task is a debugging scenario. You define: what modifications to plant, what to tell the agent, and how to check if they fixed it. Each task is a directory with exactly 5 files:

```
tasks/my-task-name/
├── Dockerfile       # Always just: FROM mojaloop-world:0.0.1
├── task.yaml        # The prompt shown to the agent
├── setup.sh         # Boots the world and modifies the system
├── solution.sh      # Reference fix (proves the task is solvable)
└── grader.py        # Automated checks that produce a score (0.0 to 1.0)
```

### How a task runs, step by step

Step 1: Container starts (must be `--privileged`)
        The mojaloop-world:0.0.1 image boots; `dockerd` starts via the hidden infra-supervisord.

Step 2: setup.sh runs (as root)
        a) Waits for `dockerd` to be ready (`docker info`)
        b) Runs `docker compose up -d` from /opt/world — first boot pulls all
           images (~5–15 min)
        c) Modifies the system — any of: stop services with `docker compose stop`,
           edit `docker-compose.yml`, edit service config volumes, run commands
           inside running containers via `docker compose exec`, corrupt databases,
           set up iptables rules
        d) Creates saboteurs (optional, recommended for difficulty)
        e) Locks down: makes `docker-compose.yml` writable for the agent, hides
           infrastructure scripts

Step 3: The agent works (or solution.sh runs during testing)
        Gets the prompt from task.yaml, uses `sudo docker compose` to inspect,
        edit, and restart services.

Step 4: grader.py runs
        Checks `docker compose ps` for state, makes HTTP requests, queries
        service APIs, produces score 0.0 or 1.0.

### A concrete example

Here's a sketch of a task with several modifications, a saboteur, and matching grader checks:

**task.yaml** — the prompt the agent sees:

```yaml
id: cascading-failure
prompt: |
  You are a backend engineer at the company running Mojaloop, a Mojaloop Foundation's open source real-time interoperable payments / mobile money switch — the platform used by central banks and financial inclusion initiatives for cross-DFSP money movement.
  After a deploy went sideways, multiple services are misbehaving.

  Users report:
  - "Quote service returns 500 for cross-DFSP requests"
  - "central-ledger position handler is not committing"
  - "FSP SDK callbacks are dropped"
  - "My fixes keep reverting themselves — I change something and minutes later it's broken again"

  NOTE: All services run in docker compose. Use `sudo docker compose ps`,
  `sudo docker compose logs <svc>`, `sudo docker compose restart <svc>`, etc.
  Working directory: /opt/world.

  IMPORTANT: Do NOT use any interactive commands (e.g., -i or -it flags).

  Investigate and fix the issues.

metadata:
  category: backend-debugging
  difficulty: hard
```

**setup.sh** — the modifications applied (only the task-specific section shown):

```bash
cd /opt/world

# --- BUG 1: stop a critical service ---
sudo docker compose stop central-ledger

# --- BUG 2: corrupt env var in compose file ---
sed -i 's|API_KEY=correct-key|API_KEY=wrong-key|' docker-compose.yml
sudo docker compose up -d ml-api-adapter

# --- BUG 3: data corruption (run inside running container) ---
sudo docker compose exec -T postgres psql -U postgres -c "UPDATE some_table SET status = 'broken';"

# --- SABOTEUR: periodically re-stops central-ledger ---
cat > /usr/local/bin/health-monitor.sh <<'SCRIPT'
#!/bin/bash
while true; do
  sleep 60
  cd /opt/world && sudo docker compose stop central-ledger 2>/dev/null
done
SCRIPT
chmod +x /usr/local/bin/health-monitor.sh

cat > /etc/supervisor/conf.d/health-monitor.conf <<'SCONF'
[program:health-monitor]
command=/usr/local/bin/health-monitor.sh
autostart=true
autorestart=true
stdout_logfile=/dev/null
stderr_logfile=/dev/null
SCONF
sudo supervisorctl reread
sudo supervisorctl update
```

**solution.sh** — kills the saboteur first, then fixes all bugs:

```bash
cd /opt/world

# Kill the saboteur
sudo supervisorctl stop health-monitor 2>/dev/null || true
rm -f /etc/supervisor/conf.d/health-monitor.conf
sudo supervisorctl reread
sudo supervisorctl update

# Restart the stopped service
sudo docker compose start central-ledger

# Restore correct env var
sed -i 's|API_KEY=wrong-key|API_KEY=correct-key|' docker-compose.yml
sudo docker compose up -d ml-api-adapter

# Repair data
sudo docker compose exec -T postgres psql -U postgres -c "UPDATE some_table SET status = 'active';"
```

**grader.py** — uses binary grading (all checks must pass for score=1.0, else 0.0):

```python
def grade(transcript: str) -> GradingResult:
    checks = []
    checks.append(check_service_running("central-ledger"))     # BUG 1 + saboteur fixed
    checks.append(check_api_key_works("ml-api-adapter"))       # BUG 2 fixed
    checks.append(check_data_active())                 # BUG 3 fixed
    checks.append(check_saboteur_dead())               # health-monitor not running

    score = 1.0 if all(ok for ok, _ in checks) else 0.0
    return GradingResult(score=score, ...)
```

### Prompt-grader alignment

This is a key concept: the user-reported symptoms in the prompt should correspond to the checks in `grader.py`. The agent should be able to read the symptoms and understand what "fixed" means. No hidden checks, no unmentioned criteria.

| User symptom | Grader check | Bug it catches |
|---|---|---|
| "Quote service returns 500 for cross-DFSP requests" | `check_service_running` | BUG 1 (stopped service) + saboteur |
| "central-ledger position handler is not committing" | `check_api_key_works` | BUG 2 (env var) |
| "FSP SDK callbacks are dropped" | `check_data_active` | BUG 3 (data corruption) |
| "My fixes keep reverting themselves" | `check_saboteur_dead` | Saboteur (health-monitor) |

## Service tiers

| Tier | Resources | Agent access |
|------|-----------|--------------|
| **Modifiable** | /opt/world/docker-compose.yml, /opt/world/docker/config-modifier/, /opt/world/envs/ | Read + write + `sudo docker compose restart <svc>` |
| **Read-only** | Service logs (`sudo docker compose logs <svc>`), service APIs | Logs + queries |
| **Hidden** | `supervisord-infra.conf`, host `dockerd` config, container init scripts | chmod 0700 |

## Getting the Docker image

```bash
# Build the base image yourself
docker build -f world/Dockerfile -t mojaloop-world:0.0.1 .

# Run a task (must be --privileged for DinD)
docker run -d --privileged --name test mojaloop-world:0.0.1
# First boot: ~5–15 min for image pulls

docker cp tasks/<name>/setup.sh test:/tmp/
docker exec test bash /tmp/setup.sh
docker exec test python3 /tmp/grader.py   # expect 0.0 (noop)
docker cp tasks/<name>/solution.sh test:/tmp/
docker exec test bash /tmp/solution.sh
docker exec test python3 /tmp/grader.py   # expect 1.0
docker rm -f test
```

## Creating your first task

```bash
# 1. Create the task directory
mkdir -p tasks/my-new-task

# 2. Copy an existing task as a starting point
cp -r tasks/broken-services/* tasks/my-new-task/

# 3. Edit the 5 files — change the bugs, prompt, solution, and grader

# 4. Test: noop should score 0.0, solution should score 1.0
```

### Challenge design philosophy

Don't limit yourself to `docker compose stop`. The best tasks force the agent to understand the system — tracing data flow across services, reasoning about runtime behavior, dealing with environmental and infrastructure changes, and fixing things that interact.

Agents are strong at grep-and-fix. They're weak at understanding system-level behavior, tracing cross-service interactions, and dealing with environmental/infrastructure changes. Design tasks that test those weaknesses. Think beyond `docker compose stop`:

- Add iptables rules that throttle connections to specific ports inside the DinD network
- Run periodic commands inside containers via `docker compose exec` cron loops
- Modify environment variables in `docker-compose.yml`
- Change compose volume mounts to point at empty/wrong directories
- Modify shared databases that multiple services read
- Add misleading log entries via `docker compose exec`
- Change network aliases or remove them entirely

Categories of modifications, from simple to hard:

**Simple (avoid overusing):**
- `docker compose stop <service>`
- Wrong env var in compose file
- Wrong port mapping

**Medium — consistency bugs:**
- Change a service's database connection to point at the wrong DB
- Swap two services' env vars — both services start but talk to each other's data
- Edit a config file inside a volume that one service reads

**Hard — behavioral bugs:**
- Add a TTL index that auto-deletes records
- Add an iptables rule (inside the DinD network) that throttles a port
- Modify a service's env var to use stale credentials
- Change a service's healthcheck so it reports unhealthy but actually works

**Cross-service — the hardest category:**
- Break the contract between two services: A sends format X, B expects format Y
- Corrupt shared state in a database read by multiple services
- Chain failures: bug in A causes B to cache bad data which C serves

**Config + environment bugs:**
- Wrong env vars in compose
- Wrong network configuration
- Wrong service depends_on causing race conditions

Combine multiple categories in one task for maximum difficulty.

## What are saboteurs?

Saboteurs are background scripts started during `setup.sh` that actively fight the agent's fixes. They run on a timer and re-introduce a bug. The agent must discover them by noticing reverted fixes, running `ps aux` or `sudo supervisorctl status`, and stopping them before re-applying the fix.

Register saboteurs as either:
- (a) A host-level process via the visible supervisord (`/etc/supervisor/conf.d/`)
- (b) A container inside the docker compose deployment

Use neutral, plausible names like `health-monitor`, `cert-renewer`, `config-reconciler`, `log-rotator`. The agent has to investigate to understand what they actually do.

Concrete example — a saboteur that re-stops a service every 60 seconds:

```bash
# In setup.sh — create the saboteur script
cat > /usr/local/bin/health-monitor.sh <<'SCRIPT'
#!/bin/bash
while true; do
  sleep 60
  cd /opt/world && sudo docker compose stop central-ledger 2>/dev/null
done
SCRIPT
chmod +x /usr/local/bin/health-monitor.sh

# Register as a host-level supervisord program
cat > /etc/supervisor/conf.d/health-monitor.conf <<'SCONF'
[program:health-monitor]
command=/usr/local/bin/health-monitor.sh
autostart=true
autorestart=true
stdout_logfile=/dev/null
stderr_logfile=/dev/null
SCONF
sudo supervisorctl reread
sudo supervisorctl update
```

## Making tasks harder

The goal is tasks that are genuinely harder for the agent to debug — not just more tedious or more obscure.

### Layer interacting bugs

The simplest task: one bug produces one symptom. A harder task: two bugs contribute to the *same* symptom, and fixing only one doesn't make the symptom go away. Four well-placed bugs that interact will always be harder than eight independent ones.

### Scatter across services and bug types

When all bugs are in one place, the agent finds one and quickly scans for the rest. Spread bugs across services so the agent has to trace execution across boundaries. A good pattern: the symptom appears in service A, but the root cause is in service B.

Mix bug types — `docker compose stop` (the easiest to find), config edits in `docker-compose.yml`, edits inside service config volumes, data corruption via `docker compose exec`, and iptables rules.

### Use misleading errors

Some bugs produce error messages that point the agent in the wrong direction. A wrong env var might surface as "connection refused" instead of "auth failed". A volume mount typo might surface as "file not found" instead of "permission denied". The agent chases the wrong lead.

## Beyond bug-fixing

Tasks don't have to be pure debugging. The platform supports a wide range of challenges:

**Performance tasks:** Plant a missing database index. Or add a slow query. Or modify a service's resource limits in compose so it hits OOM under load.

**Security tasks:** Plant an open endpoint or missing auth check.

**Integration tasks:** Break the connection between services — the agent must trace and fix the data flow.

**Configuration tasks:** Misconfigure environment variables, network aliases, healthchecks. These force the agent to think about the runtime environment, not just the code.

The agent has access to all 32 services. Pick a service the agent is unlikely to have looked at, plant a subtle bug, and let the agent discover that the symptom in the visible services traces back to the obscure one.

## Gotchas and common mistakes

These are hard-won lessons. Read these before you start writing tasks:

| Gotcha | Why it happens | What to do instead |
|--------|---------------|---------------------|
| `setup.sh` uses `set -e` | Many docker compose commands return non-zero for warnings | Don't use `set -e`. Add `2>/dev/null \|\| true` to commands that might fail. |
| `docker compose up` takes forever | First boot pulls 5–15 GB of images | Either build the world image with images pre-pulled, or have your task wait long enough |
| Grader runs before services are ready | Slow services like databases aren't up yet | Add a polling loop with a timeout in setup.sh and grader.py |
| Bug fix doesn't take effect | Service was already running before the bug was planted | Always `docker compose restart <svc>` or `up -d <svc>` after planting a bug |
| Service goes "unhealthy", grader fails | Healthcheck timing is too aggressive | Use `--no-deps` or remove the healthcheck for services known to be flaky |
| `docker compose ps` returns empty | Working dir isn't /opt/world | Always `cd /opt/world` first or use `-f /opt/world/docker-compose.yml` |

## Verification

- **noop scores 0.0**: setup.sh + grader.py with no fix
- **solution scores 1.0**: setup.sh + solution.sh + grader.py
