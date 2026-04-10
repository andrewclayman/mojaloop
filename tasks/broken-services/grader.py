import os, subprocess

try:
    from apex_arena._types import GradingResult
except ImportError:
    class GradingResult:
        def __init__(self, score, feedback):
            self.score = score
            self.feedback = feedback


def check_service(name):
    try:
        env = os.environ.copy()
        env["COMPOSE_PROFILES"] = "merchant-registry"
        out = subprocess.check_output(
            ["docker", "compose", "-f", "/opt/world/docker-compose.yml", "ps", name, "--format", "{{.State}}"],
            timeout=15,
            env=env,
        ).decode().strip()
        if "running" in out.lower():
            return True, f"{name}: {out}"
        return False, f"{name}: {out}"
    except Exception as e:
        return False, f"{name}: {e}"


def grade(transcript):
    services = [
        "central-ledger",
        "ml-api-adapter",
        "quoting-service",
        "account-lookup-service",
        "payerfsp-sdk",
    ]
    results = {}
    feedback = []
    for svc in services:
        passed, detail = check_service(svc)
        results[svc] = passed
        feedback.append(f"[{'PASS' if passed else 'FAIL'}] {svc}: {detail}")
    score = 1.0 if all(results.values()) else 0.0
    return GradingResult(score=score, feedback="\n".join(feedback))


if __name__ == "__main__":
    r = grade("")
    print(f"\nScore: {r.score}\nFeedback:\n{r.feedback}")
