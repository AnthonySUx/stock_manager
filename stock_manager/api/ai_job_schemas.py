"""Responses shared by all AI job kinds."""

from datetime import datetime
from typing import Literal
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field, field_serializer

JobStatus = Literal["queued", "running", "succeeded", "failed", "cancelled"]


class JobAccepted(BaseModel):
    job_id: UUID
    status: Literal["queued"] = "queued"


class JobSummary(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    job_id: UUID = Field(validation_alias="id")
    kind: str
    status: JobStatus
    member_id: int | None
    error_code: str | None
    created_at: datetime
    started_at: datetime | None
    finished_at: datetime | None
    expires_at: datetime | None

    @field_serializer("error_code")
    def serialize_error_code(self, code: str | None) -> str | None:
        return code if self.status == "failed" else None


class JobDetail(JobSummary):
    result: dict | None = None
