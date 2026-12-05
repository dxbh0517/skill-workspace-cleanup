# Docker cleanup

## Read-only audit

```bash
docker system df                       # totals: images, containers, volumes, build cache
docker system df -v                    # per item sizes
docker ps -a --format '{{.Names}}\t{{.Status}}\t{{.Image}}\t{{.Label "com.docker.compose.project"}}'
docker compose ls -a                   # compose projects and their config files
docker volume ls -f dangling=true      # volumes no container references
docker image ls -f dangling=true       # untagged layers
docker ps -a --format '{{.Image}}' | sort -u     # images in use (keep these)
docker inspect -f '{{.Name}} {{range .Mounts}}{{.Source}} {{end}}' $(docker ps -aq)   # bind mounts
```

## Classify

| Item | SAFE | REVIEW | KEEP |
| --- | --- | --- | --- |
| Container | exited/created, no named volume with data, from a compose project you recognise as dead | exited but holds a database volume | running |
| Compose project | — | stopped project whose config file is in a temp folder | running, or bind-mounts a folder the user uses |
| Volume | anonymous and small (< ~100 MB), older than N days, dangling | named, or a database data volume, or large | used by any container |
| Image | unused and re-pullable from a registry | unused local builds (cannot be re-pulled), large ML images | used by a container |
| Build cache | — | `docker builder prune --filter until=336h` | — |

Database volumes: dump before removal if the user might want the data
(`docker run --rm -v <vol>:/var/lib/postgresql ... pg_dumpall` or start the
old container and `pg_dump` into the shared dev Postgres).

## Apply (exact names from the approved list)

```bash
docker rm <container>                  # without -v: keeps its volumes
docker volume rm <volume>
docker image rm <repo:tag | id>
docker builder prune --filter until=336h
```

Avoid `docker system prune -a --volumes`: it removes unused images you
cannot re-pull and volumes with data.

Running stacks unrelated to the projects (AI models, monitoring, home
services) are out of scope unless the user names them.
