# track-tracker

A small serverless backend, built with Terraform on AWS, to keep track of which of my tracks I have sent to which labels, when, and what they answered.

It is a portfolio project: the goal is to practice infrastructure as code, least-privilege IAM and serverless design on a real use case (my DJ/producer project), not to ship a finished product. **It is work in progress** — see [Known limitations](#known-limitations) before using it for anything.

## Architecture

```
client ──HTTPS──> API Gateway (HTTP API) ──> Lambda (Python) ──> DynamoDB
                    POST /sents               put_sent            track-tracker
                                                 │
                                                 └──> CloudWatch Logs (14 days retention)
```

| Piece | Resource | Notes |
|---|---|---|
| API | `aws_apigatewayv2_api` (HTTP API) | `$default` stage with auto deploy, one route: `POST /sents` |
| Compute | `aws_lambda_function` | Python 3.13, arm64, packaged with `archive_file` |
| Storage | `aws_dynamodb_table` | On-demand billing, point-in-time recovery, server-side encryption, 2 GSIs |
| Permissions | one IAM role for the Lambda | Only `dynamodb:PutItem` on this table and log writes to its own log group |
| State | S3 bucket with versioning | Native state locking (`use_lockfile`), no DynamoDB lock table |

The Lambda is deliberately **not** inside a VPC: it only talks to AWS public service endpoints, and access is controlled with IAM, so a VPC would add cost (NAT or endpoints) with no benefit here.

## Repository layout

```
s3_backend_origin/     One-off bootstrap: creates the S3 bucket that stores Terraform state
track-tracker-tfs/     The tracker itself
  terraform.tf         Backend, required versions and providers
  dynamo.tf            DynamoDB table and indexes
  lambda.tf            Lambda, IAM role/policy and log group
  apigw.tf             HTTP API, integration, route, stage and invoke permission
  lambda/handler.py    Lambda code (validation + PutItem)
```

## Data model

Table `track-tracker`: partition key `track_id`, sort key `date#label`.

| Attribute | Type | Notes |
|---|---|---|
| `track_id` | string | Required. Partition key |
| `date#label` | string | Sort key. Built by the Lambda as `<sent_date>#<label>` |
| `label` | string | Required. The recipient (label, DJ, curator). Partition key of `gsi_by_label` |
| `sent_date` | string | Required. ISO-8601, e.g. `2026-10-16T14:32:00Z`. Sort key of both indexes |
| `status` | string | `Pending` (default), `Signed` or `Declined`. Accepted in any case, stored capitalized. Partition key of `gsi_by_status` |
| `response` | string | Optional. Free text |
| `track_name` | string | Optional |

The sort key is a **derived attribute**: the Lambda builds it on every write, because DynamoDB does not compute attributes. It keeps sends of the same track to different labels (or on different dates) as separate items.

### Indexes and what each query uses

| Question | Where |
|---|---|
| Everything I sent for one track | Table: `track_id = X` |
| What I sent for one track on a given day | Table: `track_id = X` and `begins_with(date#label, "2026-10-16")` |
| Everything I sent to one label, by date | `gsi_by_label` (`label` + `sent_date`) |
| Pending / signed / declined sends, optionally in a date range | `gsi_by_status` (`status` + `sent_date`) |
| Everything sent in the last month | Three queries on `gsi_by_status`, one per status, merged by the client |

A global secondary index does **not** enforce uniqueness. Only the table's primary key decides whether a write creates a new item or replaces an existing one.

## Design decisions

- **`track_id` as partition key.** The question I ask most is "what happened to this track?", and the partition key must be something known at query time. A generated delivery ID would not be known when searching, and would need an extra index. A unique ID will make sense later for tracked promo links.
- **Date and label in the sort key.** Two sends of the same track to the same label on different dates are different items, and the sends of a track come back ordered by date.
- **A status index instead of a constant partition.** An index with a constant partition key (all items under one value) would answer "everything in a date range" in one query, but it puts every item in a single partition. I chose not to add it and accept three queries instead.
- **DynamoDB instead of SQL.** A relational database would fit this data better: tracks, labels and sends are naturally relational and the questions I want to ask are easy in SQL. DynamoDB was chosen on purpose, to practice serverless design and key modelling, and because my other project (3-tier web app) already covers RDS. The cost of that choice is visible in the model: each question needs its own key or index.

## API

`POST /sents` with a JSON body:

```json
{
  "track_id": "energy",
  "label": "Example Records",
  "sent_date": "2026-10-16T14:32:00Z",
  "status": "Pending",
  "track_name": "Energy"
}
```

`status` is optional and defaults to `Pending`. Responses: `201` saved, `400` invalid input, `500` DynamoDB error.

## Deploy

Requirements: Terraform >= 1.10, AWS credentials with permissions for the resources above.

1. Create the state bucket (once). Bucket names are global, so change the name in `s3_backend_origin/main.tf` if you fork this:
   ```
   cd s3_backend_origin
   terraform init
   terraform apply
   ```
2. Point the backend of the tracker to your bucket (`track-tracker-tfs/terraform.tf`), then:
   ```
   cd ../track-tracker-tfs
   terraform init
   terraform plan
   terraform apply
   ```
3. The API URL is printed as the output `api_post_sents_url`.

Always read the plan before applying. Changing the table's key schema forces Terraform to **replace the table**, which deletes its items.

## Known limitations

This is the honest list of what is wrong or missing today:

- **The API has no authentication.** Anyone who knows the URL can write to the table. There is no authorizer and no throttling configured. It should not stay deployed like this.
- **Duplicate protection is incomplete.** The write has no condition. Sending the same track to the same label with exactly the same `sent_date` text replaces the previous item silently, and the API still answers `201`. There is also no update endpoint.
- **`sent_date` and `label` are not normalized.** Both `2026-10-16` and `2026-10-16T14:32:00Z` are accepted and used as typed, so the same send entered in two formats creates two items, and range queries (which compare text) can mix formats badly. Labels are only trimmed, so `Mixmania` and `mixmania` are different keys.
- **No single query for "everything sent in a date range"** across all statuses (see the table above).
- **Invalid base64 bodies** are not caught and end in a generic 500 from API Gateway instead of a 400.
- **Write-only API.** There are no read endpoints yet; data is inspected through the AWS console or CLI.
- **No automated tests and no CI.**
- **The bootstrap state is local.** `s3_backend_origin` keeps its own state on disk (git-ignored), so the state bucket itself is not managed from this repo by anyone who clones it.
- **Region is hardcoded** in several places, and the AWS provider block lives in `dynamo.tf`.
- **Single environment** (no stage/prod split).

## Roadmap

Roughly in this order:

1. Reject duplicates with a conditional write and a `409`, and add a proper update route for changing a send's status.
2. Normalize `sent_date` to UTC in one format and normalize labels.
3. Authentication: Cognito user pool with a JWT authorizer on the API, plus stage throttling.
4. Read endpoints: history by track, by label and by status.
5. Reminders: a scheduled EventBridge rule that finds tracks that still have no signed send after 6 weeks and notifies through SNS, so I can self-publish them. The rule is per track, not per send.
6. Tests with `pytest` and mocked AWS calls, and CI running `terraform fmt`, `validate` and the tests.
7. `prevent_destroy` on the state bucket, and variables or locals instead of hardcoded names and regions.
8. Later ideas: tracked promo links, a booking form for the artist website, and a backup of the DJ library to S3.

## Cost

Everything is pay-per-use (on-demand DynamoDB, Lambda, HTTP API) and should cost almost nothing at this volume, but check the AWS pricing pages and set up a billing alert before leaving anything deployed.
