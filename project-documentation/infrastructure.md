# Infrastructure

How the box under a kit-pipeline app is normally built. **This is how we do it, not
the only way to do it** — a project is free to diverge with a reason.

A reference, read when relevant. Not a rule, not enforced, not synced into consumer
projects. The kit ships no deploy buildspec because deploy targets vary (pipeline.md §2.7);
what does not vary in practice is the shape below, and re-deriving it per project is
how pieces get silently skipped. The one buildspec the kit does ship is the test buildspec,
which is the same in every project ("The full suite in CodeBuild", below).

Every resource in this shape is owned as Terraform in the organization's org repo, never
console clicks or CLI commands. The model, the layout and the access-and-change procedure
are in `infrastructure-terraform.md`.

**Verify against the live configuration, never against this document.** Every claim
here describes the intended shape. An infra doc written from intent drifts from the
running system, and the drift is invisible until something is exploited or falls over.
Read the actual security groups, the actual compose file, the actual nginx config.

## The standard shape

One host behind an Application Load Balancer. **The ALB terminates TLS with an ACM
certificate**; nginx on the box listens on `:80` only and proxies to application
containers, splitting by `server_name` when the host serves more than one site. The
containers bind to `127.0.0.1` only — never `0.0.0.0` — so the only way in is through
nginx. Images come from ECR, orchestrated by docker-compose with
`restart: unless-stopped`. A WAF is attached to the ALB.

**nginx compresses, because nothing else in the path does.** The ALB cannot compress a
response, and nginx's `gzip on` covers only `text/html` until told otherwise — so a
built site's scripts and styles, most of what a first visit downloads, go out
uncompressed. Every site's server block names the rest:

```nginx
gzip_types text/css application/javascript text/javascript application/json
           application/manifest+json image/svg+xml;
gzip_vary on;
```

Images other than SVG are already compressed, and compressing them again only costs CPU.

## Why not CloudFront instead of the ALB

*Recorded against the present-tense rule (§XV) because it comes up about once a year,
always in the same words: "why are we paying $16/month for a load balancer with one
target."*

**The ALB is not there to balance anything. It is there so that TLS is AWS-managed and
invisible.** That is the whole purchase, and it is why a single-target ALB is correct
rather than embarrassing.

Drop it and the certificate moves onto the box, where it expires on a timer, unattended,
and its failure mode is the site ceasing to serve HTTPS. About $194/year to never own
that is the trade, and we take it.

## Network boundaries

**A security group per tier, never one shared group.** A single group attached to both
the load balancer and the instance opens every rule to both, which is how a box ends up
directly reachable on `:80` — bypassing the WAF that the load balancer exists to enforce.

- **Load balancer group** — `:443` (and `:80` only to redirect) from `0.0.0.0/0`.
- **Instance group** — `:80`/`:443` accepted *only from the load balancer's security
  group*, referenced by group id, not by CIDR. Nothing from the open internet.
- **SSH is never open to `0.0.0.0/0`.** Use SSM Session Manager, which needs no inbound
  rule at all, or a bastion. A world-open `:22` is a standing invitation, and it is the
  rule most often added "temporarily" during a build-out and never removed.

Check what is actually attached before believing any of this is true of a given box.

## What the pipeline assumes about the box

The per-project pipeline files — the deploy buildspec, the migrate buildspec and the
backup image with its script and task definition — are project-specific precisely because
they encode these assumptions. The kit templates none of them, but the shape below is what
they all expect to find.

**They stay project-owned; this is settled, not pending.** Their differences are real
rather than drift: backup cadence and retention follow a client's own risk-versus-cost
call, and a multi-tenant project migrates an HQ database plus every tenant where a
single-database project migrates one. Templating that would force one answer onto
projects entitled to different ones. When you do need to compare, diff the file across
two projects — it is cheap, and it is the right tool for spotting a genuine improvement
worth carrying by hand.

**Images live in ECR, and a repository is created together with its lifecycle policy —
one step, never two.** Creating the repository is self-enforcing: the first push fails
without it. The policy is not. Nothing fails when it is missing; images simply accumulate
forever and the bill arrives months later. The standard policy drops untagged images after
a day and keeps the three newest images, which is roughly the last two deploys:

```json
{"rules":[
  {"rulePriority":1,
   "description":"Expire untagged after 1 day.",
   "selection":{"tagStatus":"untagged","countType":"sinceImagePushed","countUnit":"days","countNumber":1},
   "action":{"type":"expire"}},
  {"rulePriority":2,
   "description":"Expires images after 3 images created.",
   "selection":{"tagStatus":"any","countType":"imageCountMoreThan","countNumber":3},
   "action":{"type":"expire"}}]}
```

One deploy pushes several tags — `latest`, a short sha, a timestamp — that ECR counts as a
single image, plus a separate `buildcache` image which takes one of the three slots. So the
real rollback depth is the current release plus one prior. Untagged layers still referenced
by a live `buildcache` manifest list are never expired; ECR refuses to break a manifest list,
so a repository legitimately retains untagged images beyond the count.

**The deploy buildspec asserts both in `pre_build` and fails when either is missing.** That
assertion, not this document, is what prevents recurrence. No buildspec is templated, so the
requirement has to travel with the file people actually use: a service is added to an
existing project by pointing a new CodeBuild project at the same shared buildspec, never by
re-reading a setup doc. The check itself, the
read-only `ecr:GetLifecyclePolicy` grant it needs, and why it must distinguish a missing
policy from a missing permission are in `new-project-setup.md` §7a.

**Sweep established projects and every new account.** A missing policy never fails a build,
so nothing surfaces it retroactively, and an account nobody has audited is where it hides.
§7a's verify block loops every repository in a region and is the entire audit.

**Base images come from the ECR Public mirror, never `docker.io`.** Write
`FROM public.ecr.aws/docker/library/<image>:<tag>` — the same official image, served from
inside AWS. Build compute pulls anonymously from shared addresses, so every service in a
fleet deploy draws on one Docker Hub rate limit; the fleet races it and builds fail with
`429 Too Many Requests` on a change that was fine. It surfaces as a failed deploy after
the migration has already run, which is the worst point for it. Comment the `FROM` with
why, so the next Dockerfile copied from it keeps the mirror.

**Runtime configuration lives in SSM Parameter Store**, fetched by path at deploy time.
Not baked into the image, not a `.env` sitting on the box. Rotating a value is a parameter
write plus a recreate, with no rebuild.

**Client build-time config is a different thing from runtime config, and it fails
differently.** A bundler inlines its public variables at BUILD time, so by the time the
container starts the bundle is already written and no amount of correct runtime
configuration can fix it. A missing one does not crash: it falls back to a development
default and ships, which is how a customer portal reaches production with its auth client
still pointed at `http://localhost`. The build must therefore verify them itself.

**Derive the required list from the source, never from a declaration.** The build asserts
that every public variable the application code READS was actually fetched, by scanning
the source for the framework's own accessor (`import.meta.env.VITE_*` for Vite, and its
equivalent elsewhere) and checking each name against what came back from Parameter Store.

**Derive the SCOPE from the project too, never from a directory list in the buildspec.**
Start at the service's own app directory and follow the workspace dependencies the
project already declares — the service's `package.json` names each workspace package it
uses, and the root `package.json`'s `workspaces` maps each name to its directory. A
package joins the scan only when the source already in scope imports it by name, matched
against a quote-anchored import specifier so a mention in a comment pulls nothing in, and
the walk repeats from each package it adds until nothing new joins, so a shared package
that reaches another shared package is followed. A package the service never touches then
contributes no requirement.

```bash
APP_DIR="${APP_DIR:-apps/$SERVICE}"
SRC_DIRS="$APP_DIR"
# Workspace packages, name|dir, from the root manifest's own `workspaces` globs.
WORKSPACES="$(for pattern in $(jq -r '(.workspaces | if type == "object" then .packages else . end) // [] | .[]' package.json); do
  for d in $pattern; do
    [ -f "$d/package.json" ] && printf '%s|%s\n' "$(jq -r '.name // empty' "$d/package.json")" "$d"
  done
done)"
PENDING="$APP_DIR"
while [ -n "$PENDING" ]; do
  NEXT=""
  for pkg_dir in $PENDING; do
    for dep in $(jq -r '(.dependencies // {}) + (.devDependencies // {}) | keys[]' "$pkg_dir/package.json"); do
      dir="$(printf '%s\n' "$WORKSPACES" | awk -F'|' -v n="$dep" '$1 == n { print $2 }')"
      [ -n "$dir" ] || continue
      [ -d "$dir/src" ] && scan="$dir/src" || scan="$dir"
      case " $SRC_DIRS " in *" $scan "*) continue ;; esac
      # Quote-anchored, so a mention of the package in a COMMENT does not pull it
      # into scope; only a real import specifier counts.
      dep_re="$(printf '%s' "$dep" | sed 's/[.]/\\./g')"
      if grep -rqE "['\"]${dep_re}(/|['\"])" $SRC_DIRS --include='*.ts' --include='*.tsx' --exclude-dir=node_modules 2>/dev/null; then
        SRC_DIRS="$SRC_DIRS $scan"
        NEXT="$NEXT $dir"
      fi
    done
  done
  PENDING="$NEXT"
done
echo "Source scope for $SERVICE: $SRC_DIRS"
```

The required list is then every `import.meta.env.VITE_*` name `grep` finds under
`$SRC_DIRS`, each checked against what came back from Parameter Store.

The block names no directory and no package. That is the point:
the same block ships unmodified to the next repo and reads the layout out of the project
it is building. A buildspec carrying `apps/$SERVICE plus packages plus apps/shared` looks
generic and is not — it encodes one repo's shape, passes review, and has to be
re-tailored by hand for every project after it.

The source is both the consumer and the contract, which is what makes this
self-maintaining: adding a variable to a component makes it required on the next build,
and removing the last reference retires the requirement. Three other shapes were tried
first and all were wrong — worth recording so none is reinvented:

- **Keying off the Dockerfile declaring the build ARG** fails every build for a project
  that carries the plumbing and legitimately uses no public variables. The ARG is generic
  infrastructure; its presence says nothing about whether the app has any.
- **Keying off a hand-set "this project needs them" flag** goes silent the moment someone
  adds a variable and forgets to flip it — reintroducing the exact silent failure the
  check exists to prevent, while looking like it is still guarding.
- **Hardcoding the scan roots** as the app directory plus a fixed list of shared
  directories. It passes its own project's builds, so nothing surfaces the flaw: it
  demands one app's variables of a sibling that never imports the package they live in,
  and it is a fresh hand-edit in every repo that adopts it.

A dynamic lookup escapes the scan, but the bundler cannot inline one either, so it is
already broken more visibly.

**A deploy pulls one image and recreates one service.** `docker compose pull <app>`, then
`docker compose up -d --force-recreate --no-deps <app>`. `--no-deps` is what keeps the
sibling containers and nginx up while one app rolls; without it a single app deploy
restarts the whole box. Verify with `docker compose ps` and a log tail, not by assuming.

**Nothing that touches AWS holds a long-lived credential, and everything that touches AWS
runs on AWS compute.** Deploy, migrate and every other AWS-touching workload is a
CodeBuild project assuming a service role, reaching the host through SSM Session Manager
rather than an inbound SSH port. No AWS credential lives in a repository secret, and the
only remaining GitHub dependency is the git clone. **This is where a new project starts** —
standing one up on GitHub Actions intending to move it later is the expensive path.

PR CI and commit linting run on Actions by default: event-driven, high-frequency, wanting the
PR-integrated UI, and touching no AWS credential at all. A project may run its full test
suite in CodeBuild instead, with `TEST_RUNNER` `aws` ("The full suite in CodeBuild", below). Where something genuinely must
stay on Actions and still needs AWS, it uses OIDC (`role-to-assume`) — never a static key
pair.

**The carve-out is a credential whose own permissions are the safety boundary, not its
lifetime.** The rule above is about admin/infra access — broad reach, where a long-lived
credential is dangerous because of what it *could* do if it leaked. A recurring,
single-purpose trigger is a different shape: a static key scoped to nothing but
`codebuild:StartBuild` + `codebuild:BatchGetBuilds` on named project ARNs can never do
anything else, whether it lives five minutes or five years — the IAM policy is the
boundary, not the clock. That is the deploy-trigger case (`new-project-setup.md` §"Deploy
trigger credential"): create it directly in the target account, store it wherever that
project keeps secrets (`.env`, never committed), and never route it through a consultant's
admin hub-and-role chain (`cli-utilities.md`) — that chain solves a different problem
(one person, many client accounts) and has no bearing on one narrow job in one account.

**One CodeBuild service role per project, `<project>-codebuild-deploy`, shared by every
build project — the migration project included.** Not one role per project-per-workload.
Settled; provision the single role and move on.

The reason is that a per-workload split does not create a boundary between different
principals. Every build project runs buildspecs out of the same repository, authored by
the same people, reviewed the same way. A narrower role on the migration project would
defend against a buildspec that reaches for ECR or the host — but anyone able to edit
that buildspec can edit the deploy one just as easily, so the split costs provisioning
surface and buys nothing against the attacker it appears to address. The boundary that
does real work is the account: the role is reachable only from CodeBuild in the project's
own account, and it holds no credential anyone can carry away.

Scope the one role to the union of what the build projects need — ECR push on the
project's repository prefix, parameter read on the project's path, an SSM session onto
the deploy target, its own log group, and use of the source connection. Scope it to the
prefix and the path, never to `*`.

**The policy, because the prose above is not enough to write it from.** Substitute
`<project>`, `<region>` and `<account>`; every other value is literal.

```json
{
  "Version": "2012-10-17",
  "Statement": [
    { "Sid": "Logs", "Effect": "Allow",
      "Action": ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"],
      "Resource": ["arn:aws:logs:<region>:<account>:log-group:/aws/codebuild/<project>-*",
                   "arn:aws:logs:<region>:<account>:log-group:/aws/codebuild/<project>-*:*"] },

    { "Sid": "EcrAuthTokenIsAccountWideByDesign", "Effect": "Allow",
      "Action": "ecr:GetAuthorizationToken", "Resource": "*" },

    { "Sid": "EcrPushScopedToProjectPrefix", "Effect": "Allow",
      "Action": ["ecr:BatchCheckLayerAvailability", "ecr:CompleteLayerUpload",
                 "ecr:InitiateLayerUpload", "ecr:PutImage", "ecr:UploadLayerPart",
                 "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer",
                 "ecr:DescribeRepositories", "ecr:GetLifecyclePolicy"],
      "Resource": "arn:aws:ecr:<region>:<account>:repository/<project>-*" },

    { "Sid": "RuntimeConfigRead", "Effect": "Allow",
      "Action": ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath"],
      "Resource": "arn:aws:ssm:<region>:<account>:parameter/<project>/*" },

    { "Sid": "DecryptSecureStringParameters", "Effect": "Allow",
      "Action": "kms:Decrypt", "Resource": "*",
      "Condition": { "StringEquals": { "kms:ViaService": "ssm.<region>.amazonaws.com" } } },

    { "Sid": "FindTheDeployTargetByTag", "Effect": "Allow",
      "Action": "ec2:DescribeInstances", "Resource": "*" },

    { "Sid": "SsmStartSessionOnOurInstanceOnly", "Effect": "Allow",
      "Action": "ssm:StartSession",
      "Resource": "arn:aws:ec2:<region>:<account>:instance/*",
      "Condition": { "StringEquals": { "ssm:resourceTag/Project": "<project>" } } },

    { "Sid": "SsmStartSessionSshDocument", "Effect": "Allow",
      "Action": "ssm:StartSession",
      "Resource": "arn:aws:ssm:<region>::document/AWS-StartSSHSession" },

    { "Sid": "EndOwnSsmSession", "Effect": "Allow",
      "Action": ["ssm:TerminateSession", "ssm:ResumeSession"],
      "Resource": "arn:aws:ssm:<region>:<account>:session/*" },

    { "Sid": "UseTheSourceConnection", "Effect": "Allow",
      "Action": ["codeconnections:GetConnectionToken", "codeconnections:GetConnection",
                 "codeconnections:UseConnection"],
      "Resource": "<the connection ARN>" }
  ]
}
```

Three of those are the ones that get written wrong, each costing a failed deploy:

**`ssm:StartSession`, not `ssm:SendCommand`.** "An SSM session onto the deploy target"
above means the SSH `ProxyCommand`, which is `StartSession`. `SendCommand` is the
*other* thing — the no-plugin fallback for running one command and reading its output,
and the natural choice when provisioning by hand. Grant only `SendCommand` and every
`scp`/`ssh` in the deploy fails with a bare `exit status 255`, while ad-hoc verification
keeps working perfectly.

**The instance grant and the document grant are SEPARATE STATEMENTS.** A session needs
both the instance and `AWS-StartSSHSession`. The instance is tag-conditioned so the role
cannot open a session onto anything else in the account — but `AWS-StartSSHSession` is
AWS-managed and carries no tags, so the same condition on it denies every session. Put
them in one statement and the deploy still fails after the instance grant looks right.

**The denial names the wrong resource.** With the document missing, the error reads
`not authorized to perform: ssm:StartSession on resource: …:document/AWS-StartSSHSession`
— which invites another look at the instance ARN. Read the resource in the message.

**`ecr:GetLifecyclePolicy` is not implied by push.** The buildspec guard that asserts a
lifecycle policy exists needs it explicitly, alongside `ecr:DescribeRepositories`.
`ecr:PutLifecyclePolicy` is deliberately absent — the build verifies the policy, a human
creates it.

Tag the instance to match the condition (`Project=<project>`) at launch. An untagged
instance denies the session with the same message, and nothing else in the estate will
hint at why.

**The scheduled backup is the exception and keeps its own roles.** It is a different
principal on a different substrate, it is the only identity that may write to the backup
prefix, and nothing else in the estate should hold that grant — see `db-backup-pattern.md`
§"The two roles". A shared build role has no business writing backups, and the backup task
has no business pushing an image.

**Migrations run away from the box**, with `drizzle-kit` against `DATABASE_URL`, in its
own CodeBuild project gated ahead of the app deploy. The migration is versioned and logged
with the deploy rather than applied by hand over SSH.

**A deploy reaching the host over SSM lets port 22 close entirely.** An attacker then
needs AWS credentials *and* the SSH key, where an open port needs only the key. The
deploy scripts do not change — the `scp` lines, the `ssh` heredocs and the `flock` all
stay as written; only the transport underneath moves, via an SSH `ProxyCommand`.

**Install the SSM client on the operator's machine BEFORE closing the port, never after.**
The build gets its own copy — a buildspec installs `session-manager-plugin` in its
`install` phase on every run, so the pipeline half needs nothing local. The machine the
operator works from is a separate question, and it is the one that gets forgotten, because
the pipeline keeps working and hides it.

Closing `:22` removes the operator's shell too. Everything after that — an interactive
`start-session`, and the SSH `ProxyCommand` form equally — needs `session-manager-plugin`
locally, and installing it usually wants a package manager and an admin password. Get the
order wrong and access disappears at exactly the moment the cutover most needs verifying:
the deploy reports green or red and nobody can open the host to find out which is true.

**Assume the host has no second operator.** Where the AI does the host-level work, "a
human can log in and check" is not a fallback — there is no one holding a second key.
Treat operator access as part of the infrastructure and prove it works before removing
what it replaces: install the client, open a session, and do something real over it —
read a log, list the containers — rather than accepting a successful handshake as proof.

`ssm:SendCommand` runs a shell command and returns output with no local plugin at all,
which makes it a genuine fallback for "tail me that log" and a poor one for debugging. It
is a reason not to panic, never a reason to skip the install.

**The agent is not on every image.** AWS preinstalls it on Amazon Linux, Ubuntu, SLES,
AlmaLinux, macOS and Windows — **Debian is not on that list**, and a Debian host needs the
`.deb` fetched from `s3.<region>.amazonaws.com/amazon-ssm-<region>/latest/debian_amd64/`
and enabled by hand. Attaching `AmazonSSMManagedInstanceCore` to the instance role is
necessary and not sufficient; with no agent installed the role changes nothing and the
instance simply never appears in `describe-instance-information`, which reads like an IAM
problem and is not one. Check the AMI before concluding anything about permissions.

**Backups ping a dead-man's-switch.** The dump is pushed to S3 and the backup task pings a
healthcheck URL on success. A backup job that silently stops running looks exactly like a
backup job that is working, and the ping is the only thing that distinguishes them.

**A container never uses the instance role. It gets its own credential, scoped to exactly
what it calls, and the host runs at `HttpPutResponseHopLimit: 1`.**

The instance role is the host's identity: it pulls images, reads the box's settings at
deploy time and ships container logs. Whatever can reach it can do all of that — read
every parameter under the box's path, which on a shared box is every other app's secrets
too, and hand its credentials to anyone who can make the app fetch a URL of their
choosing. An app's own needs are a different and much smaller set: send mail from one
identity, read and write one bucket. Give it exactly that, and nothing on the box can
borrow the host's identity.

- **One IAM user per app**, or per container where two containers on one box are trusted
  differently — a control plane holding tokens and the tenant-facing app it serves. Its
  policy names only the actions and resources the code calls: `ses:SendEmail` and
  `ses:SendRawEmail` on one verified identity, `s3:GetObject` and `s3:PutObject` on one
  bucket prefix.
- **Terraform owns the user and its policy, never its key.** An `aws_iam_access_key`
  writes the secret into state. Create the key with the terraform skill's `aws-key.sh`, which writes it straight into
  Parameter Store as a SecureString under the app's own path, where the deploy delivers
  it like every other setting. Run again, it rotates; `--retire` removes the old key.
- **The code passes that credential to the client explicitly**, under names that say what
  it is for (`SES_ACCESS_KEY_ID`, not `AWS_ACCESS_KEY_ID`). The SDK's default chain takes
  whatever it finds first, so a missing key surfaces as some other identity working or
  failing, never as "this key is missing". A readiness check reports a missing or
  unresolvable key before the feature that needs it is offered.
- **The host keeps the role, at hop limit 1.** `1` is AWS's default: the host reaches the
  metadata service and every container on a bridge network is one hop too far. ECR login,
  the deploy's parameter reads and the `awslogs` driver all run on the host and are
  unaffected. Set it in Terraform, with `http_tokens = "required"`, so a rebuild cannot
  drift from it.
- **Rotate by overlap.** IAM allows two keys per user: create the second, update the
  parameter, refresh the container's environment, confirm, delete the first.

**`Could not load credentials from any providers` from inside a container means that
container is missing its own key.** It is never fixed by raising the hop limit — that
hands every container on the box the host's identity to make one call work.

Moving an existing box onto this pattern runs in one order, because a call path that still
relies on the role breaks the moment the hop limit drops, and silently where the code
swallows the error:

1. Find every AWS call made from inside a container — every `@aws-sdk` client, every `aws`
   CLI call in an image, every job run with `docker compose run`.
2. Give each its own user and key, and change the code to use them.
3. Deploy, and exercise each call path for real: send a mail, read and write the bucket.
4. Set the hop limit to 1, then remove those permissions from the instance role.

## The full suite in CodeBuild

For a project whose `TEST_RUNNER` is `aws` (`pipeline.md` §1.6): one CodeBuild project,
`<CODEBUILD_PROJECT_PREFIX>test`, runs the full test suite on every PR and whenever
`/deploy` finds no pass on `main`'s exact code. It is Terraform in the org repo like every
other build project. Its buildspec is the kit's `infra/codebuild/buildspec-test.yml`, which
sync writes only into a project whose `TEST_RUNNER` is `aws`; it runs
`.claude/skills/gitflow/scripts/codebuild-suite.sh`, which carries an earlier pass on the
same code fingerprint forward or runs `npm test`, and exports the fingerprint as
`FULL_SUITE_FP`.

**How a PR build behaves:**

- A PR webhook build tests the PR's head commit (`sourceVersion` `pr/<N>`, resolved to the head SHA), not its merge into `main`.
- The CodeConnections connection the build clones through also posts its status to the PR, with no further setup.
- The PR shows that status under the `buildStatusConfig` context exactly as configured — `full-suite` — linked to the build.

```hcl
resource "aws_codebuild_project" "test" {
  name          = "<CODEBUILD_PROJECT_PREFIX>test"
  service_role  = aws_iam_role.codebuild_test.arn
  build_timeout = 30

  source {
    type                = "GITHUB"
    location            = "https://github.com/<owner>/<repo>.git"
    buildspec           = "infra/codebuild/buildspec-test.yml"
    git_clone_depth     = 1
    report_build_status = true
    build_status_config {
      context = "full-suite"   # the name code-fingerprint.mjs gives the record (FULL_SUITE)
    }
  }
  artifacts { type = "NO_ARTIFACTS" }

  environment {
    compute_type    = "BUILD_GENERAL1_MEDIUM"
    image           = "aws/codebuild/standard:8.0"
    type            = "LINUX_CONTAINER"
    privileged_mode = false   # the suite builds no image

    # What the suite reaches its database with — never PLAINTEXT. PostgreSQL:
    environment_variable {
      name  = "NEON_API_KEY"
      type  = "SECRETS_MANAGER"
      value = "<project>/test:NEON_API_KEY"
    }
    environment_variable {
      name  = "NEON_PROJECT_ID"
      type  = "PARAMETER_STORE"
      value = "/<project>/test/NEON_PROJECT_ID"
    }
    # SQL Server: the DB_* keys sqlserver-drizzle.md names, the same way.
    # And every further key test/project.ts declares in envKeys, the same way: the suite
    # fails, naming it, on a declared key this project does not set.

    # Only for a database reached through a tunnel (below): the instance it opens to.
    # An instance id, not a credential.
    # environment_variable {
    #   name  = "DB_TUNNEL_INSTANCE"
    #   value = "<instance id>"
    # }
  }

  # Only for a database neither the internet nor a tunnel reaches (below).
  # vpc_config {
  #   vpc_id             = <vpc>
  #   subnets            = [<private subnet ids>]
  #   security_group_ids = [<a group the database admits>]
  # }
}

# Needs hashicorp/time in the root's required_providers.
resource "time_sleep" "codebuild_test_policy" {
  create_duration = "30s"
  triggers = {
    policy = aws_iam_role_policy.codebuild_test.policy   # the role's policy, below
  }
}

resource "aws_codebuild_webhook" "test" {
  project_name = aws_codebuild_project.test.name
  build_type   = "BUILD"
  depends_on   = [time_sleep.codebuild_test_policy]
  filter_group {
    filter {
      type    = "EVENT"
      pattern = "PULL_REQUEST_CREATED, PULL_REQUEST_UPDATED, PULL_REQUEST_REOPENED"
    }
    filter {
      type    = "BASE_REF"
      pattern = "^refs/heads/main$"
    }
  }
}
```

The source authenticates through the account's registered CodeConnections credential
(`new-project-setup.md` §7-prereq), the same clone every deploy project uses. In a public
repository add an `ACTOR_ACCOUNT_ID` filter naming the people whose PRs may build: a
pull request from a fork otherwise runs with the project's database secrets.

**The webhook waits 30 seconds after the role's policy.** Creating a webhook checks that
the project's role can use the connection, and refuses with `Access denied to connection`
when it cannot. Terraform knows no order between the two unless the webhook depends on the
policy, and a policy created seconds earlier is not yet visible to CodeBuild even then:
IAM is eventually consistent. The `time_sleep` covers both, and runs again whenever the
policy changes.

**Its own service role, `<project>-codebuild-test` — not the shared deploy role.** The one
shared role is settled because every deploy build runs code its authors already reviewed;
a PR build runs code nobody has reviewed yet, a new dependency's install scripts
included, so it gets a role that can reach nothing a deploy can. It holds only:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    { "Sid": "Logs", "Effect": "Allow",
      "Action": ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"],
      "Resource": ["arn:aws:logs:<region>:<account>:log-group:/aws/codebuild/<CODEBUILD_PROJECT_PREFIX>test",
                   "arn:aws:logs:<region>:<account>:log-group:/aws/codebuild/<CODEBUILD_PROJECT_PREFIX>test:*"] },

    { "Sid": "ReadOwnBuildsToCarryAPassForward", "Effect": "Allow",
      "Action": ["codebuild:ListBuildsForProject", "codebuild:BatchGetBuilds"],
      "Resource": "arn:aws:codebuild:<region>:<account>:project/<CODEBUILD_PROJECT_PREFIX>test" },

    { "Sid": "TheSuitesDatabaseCredentials", "Effect": "Allow",
      "Action": ["secretsmanager:GetSecretValue", "ssm:GetParameters"],
      "Resource": ["arn:aws:secretsmanager:<region>:<account>:secret:<project>/test*",
                   "arn:aws:ssm:<region>:<account>:parameter/<project>/test/*"] },

    { "Sid": "UseTheSourceConnection", "Effect": "Allow",
      "Action": ["codeconnections:GetConnectionToken", "codeconnections:GetConnection",
                 "codeconnections:UseConnection"],
      "Resource": "<the connection ARN>" }
  ]
}
```

With a tunnel (below), two statements more — open a port-forward to that one instance, and
end the build's own session:

```json
    { "Sid": "OpenTheDatabaseTunnel", "Effect": "Allow",
      "Action": "ssm:StartSession",
      "Resource": ["arn:aws:ec2:<region>:<account>:instance/<DB_TUNNEL_INSTANCE>",
                   "arn:aws:ssm:<region>::document/AWS-StartPortForwardingSession"],
      "Condition": { "BoolIfExists": { "ssm:SessionDocumentAccessCheck": "true" } } },

    { "Sid": "EndTheDatabaseTunnel", "Effect": "Allow",
      "Action": "ssm:TerminateSession",
      "Resource": "arn:aws:ssm:<region>:<account>:session/*",
      "Condition": { "StringLike": { "ssm:resourceTag/aws:ssmmessages:session-id": ["${aws:userid}*"] } } }
```

A `SecureString` parameter also needs `kms:Decrypt` conditioned on
`kms:ViaService` = `ssm.<region>.amazonaws.com`, as in the deploy role. With a `vpc_config`
(below), the role also needs the network-interface actions CodeBuild's VPC documentation lists
(`ec2:CreateNetworkInterface`, `ec2:DescribeNetworkInterfaces`, `ec2:DeleteNetworkInterface`,
`ec2:DescribeSubnets`, `ec2:DescribeSecurityGroups`, `ec2:DescribeDhcpOptions`,
`ec2:DescribeVpcs`, and `ec2:CreateNetworkInterfacePermission` scoped to the subnets).

**The deploy-trigger key gains three grants on the test project** —
`codebuild:StartBuild`, `codebuild:BatchGetBuilds` and `codebuild:ListBuildsForProject` —
so `/deploy` can find a pass and start a build (`new-project-setup.md` §7c).

### Reaching the database

**A database reachable over the internet** — Neon, or any public endpoint — needs nothing:
the build runs outside any VPC, with internet access.

**A database on an EC2 instance with no inbound route is reached through a Session Manager
tunnel.** Set `DB_TUNNEL_INSTANCE` on the project to the instance's id. The buildspec opens a
port-forward from `DB_PORT` (1433 when unset) on the build to the same port on the
instance, points `DB_SERVER` at it, and ends the session after the suite; the project needs
no `DB_SERVER` of its own. The instance runs the SSM agent with an instance profile that
lets Systems Manager manage it — the access an operator's `aws ssm start-session` already
uses — and the role carries the two statements above. No inbound rule, no VPC and no NAT
gateway; Session Manager costs nothing. A suite whose tests each make many round trips runs
as fast through it as directly: the tunnel adds milliseconds to each.

**A VPC only for a database neither reaches** — a managed database inside a VPC, with no
instance to tunnel through. The build then needs private subnets, a security group the
database admits, and a NAT gateway for the clone and `npm ci` to reach out — and a NAT
gateway bills by the hour whether or not a build runs — about $0.045 an hour in us-east-1, some $33 a month before data —
so it is the cost of choosing `aws` for such a database, not a detail.

## Container resource limits

**Set `mem_limit` on every service, and set `memswap_limit` to the same value.** A
container with no limit is an unbounded host-level risk: the kernel's OOM killer picks
its victim by footprint rather than importance, so a leak in one app can take out nginx
or a sibling — a whole-host outage. With a limit, the same leak restarts one container,
which `restart: unless-stopped` already handles.

Size from a measurement, not a guess: `docker stats --no-stream` under real load, plus
headroom for nginx and the OS. On a small host the sum of the limits must leave the OS
room to breathe.

**These hosts run without swap, deliberately — do not add it.** Swap does not prevent
the failure a memory limit prevents; it converts a fast, contained OOM kill into the
whole box thrashing on EBS, which takes every service down together and is harder to
diagnose because nothing died. Equal `mem_limit` and `memswap_limit` is what switches
swap off for a container, which is why the two are set together above. A container that
keeps hitting its ceiling needs a bigger limit or a bigger box, never swap.

## Health checks that mean something

A 200 on `/health` proves the process answers, not that it is well. A container thrashing
at its memory ceiling answers right up until it dies. Where a check is worth having, make
it touch the thing that actually fails — a database round-trip, a cache read.

## A deploy is done when the new version says so

**A deploy succeeds only when the host is serving the release just built — confirmed by
the release itself.** A 200 from `/health` after a restart is not that: if the restart
never happened, the previous container answers the same 200 and the build goes green
having changed nothing. This has happened, and it looked like a perfect deploy.

The usual cause is the shape every kit deploy shares: the build sends its host-side steps
over SSH as a heredoc on `bash`'s standard input. **Any command in that script that reads
standard input swallows every line after it**, and `bash` then reaches end of input and
exits 0. `docker compose run`, `docker exec -i` and anything prompting all read stdin by
default. The restart and the health check simply never run.

Three layers close it, and each covers a different way of failing:

1. **The health endpoint reports the version, and the deploy waits for the right one.**
   The app's `/health` returns the version baked into the image
   (`{"status":"ok","version":"1.4.2"}`); the deploy polls until the version matches the
   release it is deploying, not merely until it gets a 200.

   ```bash
   for i in $(seq 1 30); do
     if curl -fsS http://127.0.0.1:3000/health | grep -q "\"version\":\"$VERSION\""; then
       echo "serving v$VERSION"; break
     fi
     sleep 1
   done
   ```

2. **The host script is read whole before any of it runs.** Wrap the heredoc's body in a
   function and call it on the last line; `bash` must parse the whole function before
   executing it, so nothing can consume lines that have not run. Give one-off containers
   no stdin as well: `docker compose run --rm -T <service> … </dev/null`.

3. **The build trusts only a completion marker.** The host script's very last act, after
   the version check passes, prints `DEPLOY_COMPLETE v<version>`. The build captures the
   script's output and fails unless that is the last line — so a script that ends early,
   for any reason including an exit 0, fails the build and says the host is not updated.

   ```bash
   if ssh "$HOST" bash -s > /tmp/host.log 2>&1 <<EOF
   deploy_on_host() {
     # … pull, migrate, restart, wait for the version …
     echo "DEPLOY_COMPLETE v$VERSION"
   }
   deploy_on_host
   EOF
   then rc=0; else rc=$?; fi
   cat /tmp/host.log
   [ "$rc" -eq 0 ] && [ "$(tail -n 1 /tmp/host.log)" = "DEPLOY_COMPLETE v$VERSION" ] \
     || { echo "DEPLOY FAILED: v$VERSION is not confirmed serving"; exit 1; }
   ```

Test it the way it breaks, running the rendered host script through `bash -s` with stub
`docker` and `curl`: with a `docker run` that reads all of stdin, the deploy must still
complete; with the health stub answering the previous version, and with an `exit 0`
injected before the restart, the build must fail.

**The host keeps one image per service.** Once the release is confirmed serving, the host
script runs `docker image prune -af </dev/null`: every image no container runs is
deleted. A plain `prune -f` removes only images that lost their tag, and a deploy that
tags each release with its version never untags the previous one — so every release stays
on the host until its disk fills and the next deploy cannot write its files. Prune after
the version check, never before: a release that fails keeps the previous image, and the
host-side `flock` keeps a concurrent deploy's freshly pulled image out of reach.

## Logs

A bind-mounted `logs/` volume fills the root disk given long enough. Rotate them, and
set the docker daemon's own log driver limits — the defaults grow without bound.

## Scheduled workloads run in AWS, not on GitHub's clock

**Anything that runs on a schedule and touches AWS is scheduled by EventBridge Scheduler
and executed by an ECS Fargate task in the client's own account.** Not a GitHub Actions
`cron` — and when standing up a new client, do not start there intending to move it later.
The move is the expensive part.

The nightly database backup is the case that forces this, and today it is the only one.
**Its full recipe is `db-backup-pattern.md`** — the image, both IAM roles, the schedule,
the bucket lifecycle, the monitor and the restore procedure. That doc is long and
operational because it is a runbook; this section only says where it sits in the build-out.

**Why not Actions.** GitHub's Actions scheduler does not deliver reliably: measured across
two unrelated orgs, nightly backups fired 3 and 10 hours late and then, on one night, not
at all — with the status page reporting Actions operational, no incident raised, and no
record left behind, because a schedule that does not fire creates no run object. A deploy
survives that, since a human dispatched it and is watching. A nightly job has nobody
watching, so the same unreliability is silent.

**Every scheduled job needs a liveness signal — proof it RAN, not just proof it did not
fail.** This is the part that gets built wrong. An alarm on task failure cannot fire when
the task never starts: no run, no metric, no alarm, and the job is silently not happening.

**That monitor is healthchecks.io**, the same one everything else here reports to. One
vendor, one place to look. Keeping it outside AWS is deliberate, and is the same argument
as moving the compute in: a monitor sharing an account and credentials with its subject
fails alongside it. The workload belongs where its data is; the monitor belongs where the
workload is not.

## What "monitored" should mean at this scale

A memory limit plus a restart policy is self-healing with no monitoring at all.
Monitoring earns its place only when someone needs to *know* it happened. Say that
plainly rather than building a dashboard nobody reads.

## The things forgotten on the second box

None of these are interesting, and all of them are only noticed when missing. **Each
line is one command against the live account** — run them on every box, not only new
ones. An established project is where these hide, because nothing ever surfaced them.

| Check | Command | Wrong answer looks like |
|---|---|---|
| A WAF is actually attached | `aws wafv2 list-web-acls --scope REGIONAL` then `list-resources-for-web-acl` | An empty list. A project ran for months with an ALB and no WAF, and nothing anywhere reported it |
| Something reaches the box BY its IP, and that IP is Elastic | First ask whether anything does: an allowlist naming the box, a DNS record pointing at it, a partner connecting to it. Then `aws ec2 describe-instances --query 'Reservations[].Instances[].NetworkInterfaces[].Association.IpOwnerId'` | `amazon` while something depends on the IP — it **moves on stop/start**. A box reached only through the load balancer and SSM needs no Elastic IP, and the account's quota for them is small and shared |
| The instance group is not world-open | `aws ec2 describe-security-groups` | Any `0.0.0.0/0` on the *instance* group. `:80` there bypasses the WAF entirely; `:22` there is a standing invitation |
| No container can reach the instance role | `aws ec2 describe-instances --query 'Reservations[].Instances[].MetadataOptions.HttpPutResponseHopLimit'` | A `2` or higher. Every container on the box holds the host's identity — its parameters, its image pulls, and any other app's secrets on the same box |
| SSH is closed and SSM works | `aws ssm describe-instance-information` | Agent absent while `:22` is open — the port cannot be closed until the agent is proven |
| ECR repositories have a lifecycle policy | `aws ecr get-lifecycle-policy` per repository | `LifecyclePolicyNotFoundException`. Nothing fails; images accumulate and the bill arrives months later |
| Scripts and styles go out compressed | `curl -sI -H 'Accept-Encoding: gzip' https://<site>/<a script the page loads>` | No `content-encoding: gzip`. Pages compressed and scripts not is the default nginx, and the site still works, so nothing reports it |
| Swap is OFF | `swapon --show` | Any swap on a container host — it trades a contained OOM kill for host-wide thrashing |
| Containers report healthy | `docker ps` | `(unhealthy)`. Check the probe target before the app — a healthcheck pointed at a path that redirects fails forever while the app is fine |
| Every container has `mem_limit` | `docker inspect -f '{{.Name}} {{.HostConfig.Memory}}' $(docker ps -q)` | A `0`. Unbounded containers are the actual control here — this is the row that matters |
| The instance is not wildly oversized | 30-day `CPUUtilization` in CloudWatch | A flat 3% with burst credits pinned at maximum, usually left over from a build-on-the-box era |

Unattended security upgrades, disk headroom for image layers, and what happens to running
containers on reboot round out the list.

## When to stop co-hosting

There is a point where a second app stops being another container on the same box and
becomes its own host. Horizontal scaling has correctness preconditions as well as
operational ones: an app holding per-process caches does not become correct just because
a second copy is running.
