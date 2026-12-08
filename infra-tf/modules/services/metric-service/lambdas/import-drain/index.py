# Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0
"""Terraform precondition for the v0.4.0 OSI import owner-format upgrade.

Upstream runs this as a CloudFormation custom resource guard
(``infra/lib/utils/metric-grant-upgrade.ts``) before switching OSI imports
from the legacy owner-group format to ``groupsJson``. On this Terraform fork
it runs as an ``aws_lambda_invocation`` data source: the metric-service
module depends on its output, so ``terraform apply`` fails fast when any
``IMPORT#`` row on the metric import-jobs table is still ``IN_PROGRESS``.

Event: ``{"Table": "<metric-import-jobs table name>"}``. Returns ``{"status":
"ok"}`` when the drain is complete; raises otherwise so Terraform fails the
apply loudly.
"""

from __future__ import annotations

from typing import Any

import boto3


def handler(event: dict[str, Any], _context: Any) -> dict[str, Any]:
    """Allow the owner-format update once all admitted imports have finished."""
    table = event["Table"]
    pages = (
        boto3.client("dynamodb")
        .get_paginator("scan")
        .paginate(
            TableName=table,
            ConsistentRead=True,
            Select="COUNT",
            FilterExpression="begins_with(SK, :import) AND #status = :active",
            ExpressionAttributeNames={"#status": "status"},
            ExpressionAttributeValues={
                ":import": {"S": "IMPORT#"},
                ":active": {"S": "IN_PROGRESS"},
            },
        )
    )
    if any(page["Count"] for page in pages):
        raise RuntimeError(
            "Pause new OSI imports and drain active import jobs before upgrading metric grants."
        )
    return {"status": "ok", "table": table}
