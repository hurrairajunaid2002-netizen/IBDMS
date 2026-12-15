from sqlalchemy import create_engine
from sqlalchemy.ext.declarative import declarative_base
from sqlalchemy.orm import sessionmaker
import os
from urllib.parse import quote_plus

from dotenv import load_dotenv

# Automatically looks for a .env file in your backend folder and loads it
load_dotenv()

# Using local XAMPP MySQL credentials. 
# It falls back to default settings (user: root, no password) if .env variables aren't defined.
DB_USER = os.getenv("DB_USER", "root")
DB_PASSWORD = os.getenv("DB_PASSWORD", "")
DB_HOST = os.getenv("DB_HOST", "localhost")
DB_NAME = os.getenv("DB_NAME", "ibdms_db")
DB_PORT = int(os.getenv("DB_PORT", "3306"))

# Cloud databases require an encrypted connection (set DB_SSL=true there).
CONNECT_ARGS: dict = {}
if os.getenv("DB_SSL", "").strip().lower() in ("1", "true", "yes"):
    import certifi

    CONNECT_ARGS = {
        "ssl_ca": certifi.where(),
        "ssl_verify_cert": True,
        "ssl_verify_identity": True,
    }

DATABASE_URL = (
    f"mysql+pymysql://{quote_plus(DB_USER)}:{quote_plus(DB_PASSWORD)}"
    f"@{DB_HOST}:{DB_PORT}/{DB_NAME}"
)

def _ensure_database() -> None:
    """Create the MySQL database on first run so a fresh XAMPP install just works."""
    import pymysql

    conn = pymysql.connect(
        host=DB_HOST, port=DB_PORT, user=DB_USER, password=DB_PASSWORD, **CONNECT_ARGS
    )
    try:
        with conn.cursor() as cur:
            cur.execute(
                f"CREATE DATABASE IF NOT EXISTS `{DB_NAME}` "
                "CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci"
            )
        conn.commit()
    finally:
        conn.close()


_ensure_database()

engine = create_engine(
    DATABASE_URL,
    connect_args=CONNECT_ARGS,
    pool_pre_ping=True,   # Replaces connections a cloud database has dropped
    pool_size=20,         # Keeps up to 20 database connections warm for concurrent performance
    max_overflow=10,      # Safely handles unexpected temporary concurrent request spikes
    pool_recycle=3600     # Prevents "MySQL Server Has Gone Away" timeout errors
)
SessionLocal = sessionmaker(autocommit=False, autoflush=False, bind=engine)
Base = declarative_base()

def get_db():
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()