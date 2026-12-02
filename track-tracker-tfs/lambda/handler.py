import base64
import json
import logging
import os
from datetime import datetime

import boto3
from botocore.exceptions import ClientError

logger = logging.getLogger()
logger.setLevel(logging.INFO)

TABLE_NAME = os.environ["TABLE_NAME"]
ALLOWED_STATUS = {
    "pending": "Pending",
    "signed": "Signed",
    "declined": "Declined",
}
REQUIRED_FIELDS = ("track_id", "label", "sent_date")

table = boto3.resource("dynamodb").Table(TABLE_NAME)


class ValidationError(Exception):
    def __init__(self, message):
        super().__init__(message)
        self.message = message


def handler(event, context):
    try:
        payload = parse_body(event)
        item = validate(payload)
        table.put_item(Item=item)
        return respond(201, {"message": "saved", "item": item})
    except ValidationError as exc:
        return respond(400, {"error": exc.message})
    except ClientError:
        logger.exception("DynamoDB put_item failed")
        return respond(500, {"error": "failed to write to DynamoDB"})


def parse_body(event):
    if not isinstance(event, dict):
        raise ValidationError("invalid event")

    body = event.get("body", event)
    if body is None:
        raise ValidationError("missing body")

    if isinstance(body, str):
        if event.get("isBase64Encoded"):
            body = base64.b64decode(body).decode("utf-8")
        try:
            body = json.loads(body)
        except json.JSONDecodeError as exc:
            raise ValidationError("body must be JSON") from exc

    if not isinstance(body, dict):
        raise ValidationError("body must be a JSON object")

    return body


def validate(payload):
    item = {}

    for field in REQUIRED_FIELDS:
        value = payload.get(field)
        if not isinstance(value, str) or not value.strip():
            raise ValidationError(f"{field} is required and must be a non-empty string")
        item[field] = value.strip()

    try:
        datetime.fromisoformat(item["sent_date"].replace("Z", "+00:00"))
    except ValueError as exc:
        raise ValidationError("sent_date must be ISO-8601, e.g. 2026-10-16T14:32:00Z") from exc

    # Table sort key: one item per track, send time, and label.
    item["date#label"] = f"{item['sent_date']}#{item['label']}"

    # gsi_by_status partition key. Omitted status defaults to Pending.
    status = payload.get("status", "Pending")
    if not isinstance(status, str) or status.strip().lower() not in ALLOWED_STATUS:
        raise ValidationError("status must be Pending, Signed, or Declined")
    item["status"] = ALLOWED_STATUS[status.strip().lower()]

    for optional in ("response", "track_name"):
        if optional in payload and payload[optional] is not None:
            value = payload[optional]
            if not isinstance(value, str):
                raise ValidationError(f"{optional} must be a string")
            item[optional] = value

    return item


def respond(status_code, body):
    return {
        "statusCode": status_code,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body),
    }
