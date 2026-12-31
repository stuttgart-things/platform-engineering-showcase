# DAGGER

## PY LINT

Uses the module [python](https://github.com/stuttgart-things/dagger/tree/main/python), which needs Dagger 1.0 or later.

```bash
dagger call -m github.com/stuttgart-things/dagger/python@v1.1.0 \
lint --src dagger/python-webapp --paths .

dagger call -m github.com/stuttgart-things/dagger/python@v1.1.0 \
format-check --src dagger/python-webapp --paths .
```

`lint` fails for this example on purpose: `app.py` has an unused variable.

## BUILD IMAGE

```bash
dagger call -m https://github.com/stuttgart-things/dagger/docker@v1.0.0 \
build-and-push \
--source dagger/python-webapp \
--repository-name dagger/python-webapp \
--registry-url ttl.sh \
--tag 1.2.3 \
-vv --progress plain
```


## SCAN IMAGE

```bash
dagger call -m https://github.com/stuttgart-things/dagger/trivy@v1.0.0 scan-image \
--image-ref ttl.sh/dagger/python-webapp:1.2.3 \
--progress plain -vv \
export --path=/tmp/python-webapp-trivy.json
```



dagger call -m . run-pr-check --policy /home/sthings/projects/bosch/platform-engineering-showcase/kyverno/policies --source /tmp/platform-engineering-showcase/  -vv --progress plain

dagger call -m . kyverno-validation --policy /home/sthings/projects/bosch/platform-engineering-showcase/kyverno/policies --resource /home/sthings/projects/bosch/platform-engineering-showcase/crossplane/postgres-db/backstage/resources -vv --progress plain


dagger call -m . get-changed-files --source /tmp/platform-engineering-showcase -vv --progress plain

dagger call -m github.com/stuttgart-things/dagger/kyverno@v1.0.0 validate --policy /home/sthings/projects/bosch/platform-engineering-showcase/kyverno/policies --resource /home/sthings/projects/bosch/platform-engineering-showcase/crossplane/postgres-db/backstage/resources -vv --progress plain
