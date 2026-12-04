# track-tracker

A small serverless backend, built with Terraform on AWS, to keep track of which of my tracks I have sent to which labels, when, and what they answered.

It is a portfolio project: the goal is to practice infrastructure as code, least-privilege IAM and serverless design on a real use case (my DJ/producer project), not to ship a finished product. **It is work in progress** — see [Known limitations](#known-limitations) before using it for anything.

## Architecture

```
client ──(1) email + password──> Cognito user pool (returns JWT tokens)
   │
   └──(2) HTTPS + Bearer token──> API Gateway (HTTP API) ──> Lambda (Python) ──> DynamoDB
                                    POST /sents               put_sent            track-tracker
                                    JWT authorizer               │
                                                                 └──> CloudWatch Logs (14 days retention)
```

| Piece | Resource | Notes |
|---|---|---|
| API | `aws_apigatewayv2_api` (HTTP API) | `$default` stage with auto deploy, one route: `POST /sents` |
| Auth | `aws_cognito_user_pool` + JWT `aws_apigatewayv2_authorizer` | Users are created by an admin only (no self sign-up). `POST /sents` requires a valid token from this pool and app client |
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
  apigw.tf             HTTP API, JWT authorizer, integration, route, stage and invoke permission
  cognito.tf           Cognito user pool (admin-created users only) and public app client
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
- **Cognito with the built-in JWT authorizer.** API Gateway validates the token itself (signature, expiry, issuer and audience), so there is no authorizer Lambda to write or pay for. Self sign-up is disabled: users are created by an admin. The pool has deletion protection, so a `destroy` or a forced replacement cannot delete its users.
- **A public app client with `USER_PASSWORD_AUTH`, and no scopes yet.** A token can be requested with a single CLI or `curl` call. A client secret would sit on the same machine as the password, so it would only add a `SECRET_HASH` to every call. Without scopes on the route, the authorizer accepts both ID tokens (`aud` claim) and access tokens (`client_id` claim). Requiring a scope would reject ID tokens, but with a single user who can do everything it was left out for now.

## API

`POST /sents` with a Cognito token in the `Authorization` header (`Bearer <token>`, preferably the access token) and a JSON body:

```json
{
  "track_id": "Energy",
  "label": "Example Records",
  "sent_date": "2026-10-16T14:32:00Z",
  "status": "Pending",
  "track_name": "Energy"
}
```

`status` is optional and defaults to `Pending`. Responses: `201` saved, `400` invalid input, `401` missing or invalid token (returned by API Gateway, the Lambda is not invoked), `500` DynamoDB error. See [Testing the API with Postman](#testing-the-api-with-postman) to get a token.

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
3. The API URL is printed as the output `api_post_sents_url`, and the Cognito IDs as `cognito_user_pool_id` and `cognito_user_pool_client_id`. Users are not managed by Terraform: see [Testing the API with Postman](#testing-the-api-with-postman) to create one and get a token.

Always read the plan before applying. Changing the table's key schema forces Terraform to **replace the table**, which deletes its items. `terraform destroy` stops with an error at the Cognito user pool on purpose (deletion protection): set `deletion_protection` to `INACTIVE` and apply first if you really want to delete it and its users.

## Testing the API with Postman

The Postman setup is not stored in this repository. This section describes it so it can be recreated: a `TrackTracker` collection with three requests, a `TrackTracker` environment for the tokens, and Postman Vault for the password.

### Requirements

- **App client** (`aws_cognito_user_pool_client` in `cognito.tf`):
  - `explicit_auth_flows` includes `ALLOW_USER_PASSWORD_AUTH` (log in with email and password) and `ALLOW_REFRESH_TOKEN_AUTH` (renew the tokens without the password).
  - No client secret (`generate_secret = false`). With a secret, every request to Cognito would also need a `SECRET_HASH`.
- **Values from Terraform.** Run `terraform output` in `track-tracker-tfs` to get `cognito_user_pool_id`, `cognito_user_pool_client_id` and `api_post_sents_url`. After a `destroy` and a new `apply`, the API URL and the app client ID change (the user pool and its users are kept), so update them in Postman.

### Create the Cognito user (AWS CLI, once)

Terraform creates the user pool, not its users. Create yours with three commands: create the user, set a permanent password and check its status. Each command is a single line, so they work as they are in PowerShell and in bash. `<user-pool-id>` is the `cognito_user_pool_id` output; `<your-email>` and `<your-password>` are your own.

1. Create the user with its email already verified, without sending the invitation email:
   ```
   aws cognito-idp admin-create-user --region eu-south-2 --user-pool-id <user-pool-id> --username "<your-email>" --user-attributes "Name=email,Value=<your-email>" "Name=email_verified,Value=true" --message-action SUPPRESS
   ```
2. Set a permanent password:
   ```
   aws cognito-idp admin-set-user-password --region eu-south-2 --user-pool-id <user-pool-id> --username "<your-email>" --password '<your-password>' --permanent
   ```
3. Check the user's status. It must return `"CONFIRMED"`:
   ```
   aws cognito-idp admin-get-user --region eu-south-2 --user-pool-id <user-pool-id> --username "<your-email>" --query UserStatus
   ```

Notes:

- **`--permanent` is required.** Without it the user stays in `FORCE_CHANGE_PASSWORD`, and `GetAccessToken` returns a `NEW_PASSWORD_REQUIRED` challenge instead of tokens.
- The password must meet the pool's password policy in `cognito.tf`: at least 12 characters, with lowercase, uppercase, numbers and symbols.
- A password typed in a command stays in the shell history: remove it afterwards.
- This is the password stored in Postman Vault as the `password` secret.

### Environment and Vault

The `TrackTracker` environment only holds the tokens, which the request scripts fill in:

| Variable | Content | Set by |
|---|---|---|
| `accessToken` | Cognito access token | Scripts of `GetAccessToken` and `GetRefreshToken` |
| `idToken` | Cognito ID token | Scripts of `GetAccessToken` and `GetRefreshToken` |
| `refreshToken` | Cognito refresh token | Script of `GetAccessToken` |

**The password is not in the environment.** It is a secret named `password` in Postman Vault, and the requests reference it as `{{vault:password}}`. The Vault is encrypted and local to each machine (it is not synced to the Postman cloud), so everyone who uses the collection creates their own `password` secret. Runs outside the Postman app, such as Newman in CI, cannot read it.

### Requests

#### 1. `GetAccessToken` (log in)

- `POST https://cognito-idp.eu-south-2.amazonaws.com/`
- Headers:
  - `Content-Type: application/x-amz-json-1.1`
  - `X-Amz-Target: AWSCognitoIdentityProviderService.InitiateAuth`. Cognito uses one URL for all its operations, and this header selects the operation.
- Body (raw JSON):
  ```json
  {
    "AuthFlow": "USER_PASSWORD_AUTH",
    "ClientId": "<cognito_user_pool_client_id>",
    "AuthParameters": {
      "USERNAME": "<your-email>",
      "PASSWORD": "{{vault:password}}"
    }
  }
  ```
- Script in **Scripts → Post-response**, which saves the tokens in the environment:
  ```js
  const auth = pm.response.json().AuthenticationResult;
  pm.environment.set("accessToken", auth.AccessToken);
  pm.environment.set("idToken", auth.IdToken);
  if (auth.RefreshToken) pm.environment.set("refreshToken", auth.RefreshToken);
  ```
- Response `200 OK`: `AuthenticationResult` with `AccessToken`, `IdToken`, `RefreshToken`, `ExpiresIn` (3600 seconds) and `TokenType`.

#### 2. `GetRefreshToken` (renew the tokens without logging in again)

- Same URL and headers as `GetAccessToken`.
- Body:
  ```json
  {
    "AuthFlow": "REFRESH_TOKEN_AUTH",
    "ClientId": "<cognito_user_pool_client_id>",
    "AuthParameters": { "REFRESH_TOKEN": "{{refreshToken}}" }
  }
  ```
- Same post-response script as `GetAccessToken`. In this flow Cognito does not return a new refresh token (unless refresh token rotation is enabled), so the script only overwrites `refreshToken` when the response includes one.

#### 3. `PostNewTrack` (protected request to the API)

- `POST <api_post_sents_url>`
- Authorization: **Bearer Token** with `{{accessToken}}`. Postman builds the `Authorization: Bearer ...` header.
- Body:
  ```json
  {
    "track_id": "Energy",
    "label": "ABCrecords",
    "sent_date": "2026-12-01T10:00:00Z"
  }
  ```
- Response `201 Created`. The Lambda adds `date#label` and `status`:
  ```json
  {
    "message": "saved",
    "item": {
      "track_id": "Energy",
      "label": "ABCrecords",
      "sent_date": "2026-12-01T10:00:00Z",
      "date#label": "2026-12-01T10:00:00Z#ABCrecords",
      "status": "Pending"
    }
  }
  ```

The request uses the access token, which is the one meant for APIs. The API would also accept the ID token (see [Design decisions](#design-decisions)); `idToken` is kept in the environment in case a future request needs it.

### Day-to-day flow

1. The first time: create the Cognito user (see above) and a `password` secret in Postman Vault with its password.
2. Select the `TrackTracker` environment in Postman.
3. Send `GetAccessToken`. Its script fills in `accessToken`, `idToken` and `refreshToken`.
4. Send protected requests such as `PostNewTrack`.
5. When the access token expires (after 1 hour), the API answers `401`: send `GetRefreshToken` and repeat the request. When the refresh token expires too (after 30 days), send `GetAccessToken` again.

### Security notes

- No request contains credentials or tokens typed by hand: the password is in the Vault, and the tokens are in environment variables filled in by the scripts.
- The tokens are temporary, but do not share or export the environment with its values. If the collection is ever exported to this repository, check first that it contains no secrets.

## Known limitations

This is the honest list of what is wrong or missing today:

- **No throttling, and no authorization beyond sign-in.** `POST /sents` requires a valid Cognito token, but the stage has no throttling, so a token holder can call it without limits. Every user of the pool can do everything (no scopes), and ID tokens are accepted as well as access tokens.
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
3. Stage throttling. Authentication (Cognito user pool and JWT authorizer) is already done.
4. Read endpoints: history by track, by label and by status.
5. Reminders: a scheduled EventBridge rule that finds tracks that still have no signed send after 6 weeks and notifies through SNS, so I can self-publish them. The rule is per track, not per send.
6. Tests with `pytest` and mocked AWS calls, and CI running `terraform fmt`, `validate` and the tests.
7. `prevent_destroy` on the state bucket, and variables or locals instead of hardcoded names and regions.
8. Later ideas: tracked promo links, a booking form for the artist website, and a backup of the DJ library to S3.

## Cost

Everything is pay-per-use (on-demand DynamoDB, Lambda, HTTP API, and Cognito Lite, billed per monthly active user with a free tier) and should cost almost nothing at this volume, but check the AWS pricing pages and set up a billing alert before leaving anything deployed.
