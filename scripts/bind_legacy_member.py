"""List or bind stock manager's unclaimed legacy members."""

import argparse
import sys

from sqlalchemy import select

from stock_manager.api.auth import legacy_enabled
from stock_manager.api.db import SessionLocal, begin_account_write
from stock_manager.api.models import Account, HouseholdMember
from stock_manager.api.space_scope import legacy_id
from stock_manager.api.space_services import bind_legacy_member


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("account_id", type=int, nargs="?")
    parser.add_argument("member_id", type=int, nargs="?")
    parser.add_argument("--apply", action="store_true")
    args = parser.parse_args(argv)
    if (args.account_id is None) != (args.member_id is None) or (args.apply and args.account_id is None):
        parser.error("Specify both IDs to preview or apply a binding")

    with SessionLocal() as db:
        if args.account_id is None:
            print("Unbound legacy members")
            for row in db.scalars(select(HouseholdMember).where(
                HouseholdMember.space_id == legacy_id(db), HouseholdMember.account_id.is_(None),
                HouseholdMember.archived_at.is_(None),
            ).order_by(HouseholdMember.id)):
                print(row.id, row.name, row.created_at.isoformat())
            print("Active accounts")
            for row in db.scalars(select(Account).where(Account.state == "active").order_by(Account.id)):
                print(row.id, row.display_name, row.created_at.isoformat())
            return 0

        try:
            if not legacy_enabled():
                raise ValueError()
            begin_account_write(db)
            account = db.get(Account, args.account_id, with_for_update=True)
            if account is None or account.state != "active":
                raise ValueError()
            _, member = bind_legacy_member(db, account, args.member_id)
            print(f"Bind member {member.id} ({member.name}) to account {account.id} ({account.display_name})")
            if args.apply:
                db.commit()
        except Exception:
            print("Cannot bind this legacy member", file=sys.stderr)
            return 1
        return 0


if __name__ == "__main__":
    raise SystemExit(main())
