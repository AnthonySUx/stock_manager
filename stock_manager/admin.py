"""Export deleted subjects for the shared account service's restore command."""

import argparse

from sqlalchemy import select

from stock_manager.api.db import SessionLocal
from stock_manager.api.models import Account, DeletedSubject


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["deleted-subjects"])
    parser.parse_args(argv)
    with SessionLocal() as db:
        deleted = select(DeletedSubject.subject).union(
            select(Account.subject).where(Account.state == "deleted")
        ).order_by("subject")
        for subject in db.scalars(deleted):
            print(subject)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
