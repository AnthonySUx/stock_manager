# Command-line tool

The original command-line tool still works for managing stock on one
computer. It is no longer developed.

It uses a local **SQLite** file and needs no server, Docker or MySQL. It does
not share data with the app or the server.

## Commands

```bash
python3 -m stock_manager --help
python3 -m stock_manager init            # create the database
python3 -m stock_manager add             # add an item, asking for each field
python3 -m stock_manager list
python3 -m stock_manager search
python3 -m stock_manager edit
python3 -m stock_manager consume
python3 -m stock_manager delete
python3 -m stock_manager remind          # items that expire soon
python3 -m stock_manager settings
```

Shopping list:

```bash
python3 -m stock_manager restock list
python3 -m stock_manager restock add
python3 -m stock_manager restock done    # mark bought, fully or in part, and add to stock
python3 -m stock_manager restock edit
python3 -m stock_manager restock delete
```

Cleanup:

```bash
python3 -m stock_manager clean restock          # remove done shopping items
python3 -m stock_manager clean stock            # remove consumed items
python3 -m stock_manager clean stock --expired  # remove expired items instead
python3 -m stock_manager clean stock --all      # remove consumed and expired items
```

Most commands are interactive. `consume` and `delete` can add what was used
to the shopping list. For items with no expiry date, enter `infinite`.

## Database and settings

By default the tool uses `stock.db` in the current directory. Most commands
accept `--database` (`-d`) to use another file:

```bash
python3 -m stock_manager init -d stock.db
```

`settings` stores the default database path and the number of days before an
item counts as expiring soon (2 by default) in a user-level `settings.json`.
`remind` runs only when you call it. Nothing runs in the background.
