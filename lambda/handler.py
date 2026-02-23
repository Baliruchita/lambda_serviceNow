import json
import os
import logging
import base64
import urllib.request
import urllib.error
import boto3
from typing import Tuple

logger = logging.getLogger()
logger.setLevel(logging.INFO)

sqs = boto3.client("sqs")

QUEUE_URL = os.environ["QUEUE_URL"]
SNOW_INSTANCE = os.environ["SNOW_INSTANCE"]        
SNOW_USERNAME = os.environ["SNOW_USERNAME"]
SNOW_PASSWORD = os.environ["SNOW_PASSWORD"]
SNOW_TABLE = os.environ.get("SNOW_TABLE", "incident")

def _servicenow_url() -> str:
    # Example: https://dev12345.service-now.com/api/now/table/incident
    return f"https://{SNOW_INSTANCE}.service-now.com/api/now/table/{SNOW_TABLE}"

def _basic_auth_header(username: str, password: str) -> str:
    token = base64.b64encode(f"{username}:{password}".encode("utf-8")).decode("utf-8")
    return f"Basic {token}"

def create_servicenow_record(payload: dict) -> Tuple[bool, str]:
    """
    Creates a record in ServiceNow.
    Returns (success, message).
    Uses standard library urllib to avoid external deps.
    """
    url = _servicenow_url()
    headers = {
        "Content-Type": "application/json",
        "Accept": "application/json",
        "Authorization": _basic_auth_header(SNOW_USERNAME, SNOW_PASSWORD)
    }

    # Map your event to ServiceNow fields as needed
    # For 'incident' table, 'short_description' is commonly used
    body = {
        "short_description": f"Event received by Lambda: {payload.get('detail-type') or payload.get('source') or 'Event'}",
        "description": json.dumps(payload, ensure_ascii=False)
    }
    data = json.dumps(body).encode("utf-8")

    req = urllib.request.Request(url, data=data, headers=headers, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            status = resp.getcode()
            resp_body = resp.read().decode("utf-8")
            if 200 <= status < 300:
                logger.info("ServiceNow record created. Status=%s Body=%s", status, resp_body)
                return True, "ServiceNow record created"
            else:
                logger.error("ServiceNow returned non-2xx. Status=%s Body=%s", status, resp_body)
                return False, f"ServiceNow error: HTTP {status}"
    except urllib.error.HTTPError as e:
        err_body = e.read().decode("utf-8") if e.fp else str(e)
        logger.exception("HTTPError calling ServiceNow: %s | Body=%s", e, err_body)
        return False, f"HTTPError: {e.code}"
    except urllib.error.URLError as e:
        logger.exception("URLError calling ServiceNow: %s", e)
        return False, "URLError"
    except Exception as e:
        logger.exception("Unexpected error calling ServiceNow: %s", e)
        return False, "UnexpectedError"

def send_to_sqs(message: dict) -> str:
    response = sqs.send_message(
        QueueUrl=QUEUE_URL,
        MessageBody=json.dumps(message)
    )
    msg_id = response.get("MessageId")
    logger.info("Sent to SQS. MessageId=%s", msg_id)
    return msg_id

def is_sqs_event(event: dict) -> bool:
    return isinstance(event, dict) and "Records" in event and len(event["Records"]) > 0 and \
           event["Records"][0].get("eventSource") == "aws:sqs"

def handle_eventbridge_event(event: dict):
    """
    Branch 1: EventBridge → Lambda
    IF ServiceNow create succeeds: OK
    ELSE: enqueue the payload to SQS
    """
    logger.info("Processing EventBridge event")
    success, msg = create_servicenow_record(event)
    if success:
        logger.info("ServiceNow OK (EventBridge path)")
        return {"status": "ok", "path": "eventbridge", "servicenow": "created"}
    else:
        logger.warning("ServiceNow failed (EventBridge path). Sending to SQS. Reason=%s", msg)
        message_body = {
            "retry_source": "sqs",
            "original_event": event
        }
        message_id = send_to_sqs(message_body)
        return {"status": "queued", "path": "eventbridge", "messageId": message_id}

def handle_sqs_event(event: dict):
    """
    Branch 2: SQS → Lambda
    For each record, try ServiceNow.
    IF it fails, raise to let SQS/Lambda retry & DLQ handle it.
    """
    logger.info("Processing SQS batch with %d record(s)", len(event["Records"]))
    failures = []

    for rec in event["Records"]:
        try:
            body = json.loads(rec["body"])
        except json.JSONDecodeError:
            logger.error("Invalid JSON in SQS message body. MessageId=%s Body=%s", rec.get("messageId"), rec.get("body"))
            # Fail this record; it will retry/then DLQ
            failures.append({"itemIdentifier": rec["messageId"]})
            continue

        payload = body.get("original_event") or body  # backward-compatible
        success, msg = create_servicenow_record(payload)
        if not success:
            logger.error("ServiceNow failed (SQS path). MessageId=%s Reason=%s", rec.get("messageId"), msg)
            # To keep the message in the queue for retry, mark as failed
            failures.append({"itemIdentifier": rec["messageId"]})
        else:
            logger.info("ServiceNow OK (SQS path). MessageId=%s", rec.get("messageId"))

    # Partial batch response (Lambda SQS feature). If any failed, return their IDs.
    # If none failed, return empty list.
    return {"batchItemFailures": failures}

def lambda_handler(event, context):
    """
    Two if/else branches as requested:

    1) IF EventBridge event: try ServiceNow; ELSE send to SQS
    2) IF SQS event: try ServiceNow per message; ELSE failure keeps in queue for retry/DLQ
    """
    logger.info("Received event: %s", json.dumps(event))

    # --- IF/ELSE #1: Determine source ---
    if is_sqs_event(event):
        # SQS → Lambda branch
        result = handle_sqs_event(event)
        # Partial batch response expected by SQS → Lambda
        return result
    else:
        # EventBridge → Lambda branch
        result = handle_eventbridge_event(event)
        return {
            "statusCode": 200,
            "body": json.dumps(result)
        }