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

Table `track-tracker` (partition key `track_id`, sort key `label`):

| Attribute | Type | Notes |
|---|---|---|
| `track_id` | string | Required. Partition key |
| `label` | string | Required. Sort key. The recipient (label) |
| `sent_date` | string | Required. ISO-8601, e.g. `2026-10-16T14:32:00Z` |
| `record_type` | string | Always `"SENT"`. Partition key of `gsi_by_sent_date` |
| `status` | string | Optional: `pending`, `signed` or `declined` |
| `response` | string | Optional. Free text |
| `track_name` | string | Optional |

Indexes:

- `gsi_by_label` (`label` + `sent_date`): all sends to one label, ordered by date.
- `gsi_by_sent_date` (`record_type` + `sent_date`): all sends in a date range, any label. Using a constant partition key is a known trade-off: it puts every item in one partition, which is fine at this scale but would not scale.

## API

`POST /sents` with a JSON body:

```json
{
  "track_id": "energy",
  "label": "Example Records",
  "sent_date": "2026-10-16T14:32:00Z",
  "status": "pending",
  "track_name": "Energy"
}
```

Responses: `201` saved, `400` invalid input, `500` DynamoDB error.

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

Always read the plan before applying.

## Known limitations

This is the honest list of what is wrong or missing today:

- **The API has no authentication.** Anyone who knows the URL can write to the table. There is no authorizer and no throttling configured. It should not stay deployed like this.
- **Re-sending the same track to the same label overwrites the previous record.** The table key is `track_id` + `label`, and `PutItem` has no condition, so the first send is lost and the API still answers `201`. Global secondary indexes do not affect this: only the table's primary key decides whether an item is new. The date needs to be part of the table key.
- **`sent_date` is not normalized.** Both `2026-10-16` and `2026-10-16T14:32:00Z` are accepted, and since the value is a sort key in the indexes (compared as text), range queries can mix formats badly.
- **`status` is optional** and has no default, although a reminder feature will depend on it.
- **Write-only API.** There are no read endpoints yet; data is inspected through the AWS console or CLI.
- **No automated tests and no CI.**
- **The bootstrap state is local.** `s3_backend_origin` keeps its own state on disk (git-ignored), so the state bucket itself is not managed from this repo by anyone who clones it.
- **Region and provider configuration are repeated** across files instead of using variables.
- **Single environment** (no stage/prod split).

## Roadmap

Roughly in this order:

1. Fix the key schema so every send is kept (date in the table sort key), and normalize `sent_date` to UTC.
2. Default `status` to `pending` in the Lambda.
3. Authentication: Cognito user pool with a JWT authorizer on the API, plus stage throttling.
4. Read endpoints: history by track and by label.
5. Reminders: a scheduled EventBridge rule that checks for tracks without a positive answer after 6 weeks and notifies through SNS, so I can self-publish them.
6. Tests with `pytest` and mocked AWS calls, and CI running `terraform fmt`, `validate` and the tests.
7. `prevent_destroy` on the state bucket and variables instead of hardcoded regions.
8. Later ideas: tracked promo links, a booking form for the artist website, and a backup of the DJ library to S3.

## Cost

Everything is pay-per-use (on-demand DynamoDB, Lambda, HTTP API) and should cost almost nothing at this volume, but check the AWS pricing pages and set up a billing alert before leaving anything deployed.
