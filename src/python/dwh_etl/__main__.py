"""Allow ``python -m dwh_etl``."""

import sys

from dwh_etl.cli import main

sys.exit(main())
