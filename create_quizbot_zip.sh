#!/usr/bin/env bash
set -euo pipefail

OUTDIR="quizbotshivay"
ZIPNAME="${OUTDIR}.zip"

# Remove previous output if exists
rm -rf "$OUTDIR" "$ZIPNAME"
mkdir -p "$OUTDIR"

# Write files
cat > "$OUTDIR/config.py" <<'PY'
# config.py
# Loads configuration from .env

import os
from dotenv import load_dotenv

load_dotenv()

BOT_TOKEN = os.getenv("BOT_TOKEN")
if not BOT_TOKEN:
    raise RuntimeError("BOT_TOKEN not set in .env")

ADMIN_ID = os.getenv("ADMIN_ID")
if not ADMIN_ID:
    raise RuntimeError("ADMIN_ID not set in .env")

try:
    ADMIN_ID = int(ADMIN_ID)
except ValueError:
    raise RuntimeError("ADMIN_ID must be an integer in .env")
PY

cat > "$OUTDIR/database.py" <<'PY'
# database.py
# SQLite database layer for quizzes, scores, and active polls.

import sqlite3
import json
import time
from typing import List, Optional, Dict, Any

DB_PATH = "quizbot.db"

def get_conn():
    conn = sqlite3.connect(DB_PATH, check_same_thread=False)
    conn.row_factory = sqlite3.Row
    return conn

def init_db():
    conn = get_conn()
    cur = conn.cursor()
    cur.execute("""
    CREATE TABLE IF NOT EXISTS quizzes (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        question TEXT NOT NULL,
        options TEXT NOT NULL,
        correct_option INTEGER NOT NULL,
        created_by TEXT,
        created_at INTEGER
    )
    """)
    cur.execute("""
    CREATE TABLE IF NOT EXISTS scores (
        user_id INTEGER PRIMARY KEY,
        username TEXT,
        score INTEGER DEFAULT 0,
        updated_at INTEGER
    )
    """)
    cur.execute("""
    CREATE TABLE IF NOT EXISTS active_polls (
        poll_id TEXT PRIMARY KEY,
        quiz_id INTEGER NOT NULL,
        chat_id INTEGER NOT NULL,
        created_at INTEGER
    )
    """)
    cur.execute("""
    CREATE TABLE IF NOT EXISTS poll_answers (
        poll_id TEXT NOT NULL,
        user_id INTEGER NOT NULL,
        counted INTEGER DEFAULT 0,
        answered_at INTEGER,
        PRIMARY KEY(poll_id, user_id)
    )
    """)
    conn.commit()
    conn.close()

# Initialize DB on import
init_db()

# Quiz helpers
def add_quiz(question: str, options: List[str], correct_option: int, created_by: Optional[str] = None) -> int:
    conn = get_conn()
    cur = conn.cursor()
    cur.execute(
        "INSERT INTO quizzes (question, options, correct_option, created_by, created_at) VALUES (?, ?, ?, ?, ?)",
        (question, json.dumps(options, ensure_ascii=False), correct_option, created_by, int(time.time()))
    )
    qid = cur.lastrowid
    conn.commit()
    conn.close()
    return qid

def get_quiz_by_id(qid: int) -> Optional[Dict[str, Any]]:
    conn = get_conn()
    cur = conn.cursor()
    cur.execute("SELECT * FROM quizzes WHERE id = ?", (qid,))
    row = cur.fetchone()
    conn.close()
    if not row:
        return None
    return {
        "id": row["id"],
        "question": row["question"],
        "options": json.loads(row["options"]),
        "correct_option": row["correct_option"],
        "created_by": row["created_by"],
        "created_at": row["created_at"]
    }

def get_all_quizzes() -> List[Dict[str, Any]]:
    conn = get_conn()
    cur = conn.cursor()
    cur.execute("SELECT * FROM quizzes ORDER BY id")
    rows = cur.fetchall()
    conn.close()
    result = []
    for row in rows:
        result.append({
            "id": row["id"],
            "question": row["question"],
            "options": json.loads(row["options"]),
            "correct_option": row["correct_option"],
            "created_by": row["created_by"],
            "created_at": row["created_at"]
        })
    return result

# Active polls mapping
def add_active_poll(poll_id: str, quiz_id: int, chat_id: int):
    conn = get_conn()
    cur = conn.cursor()
    cur.execute("INSERT OR REPLACE INTO active_polls (poll_id, quiz_id, chat_id, created_at) VALUES (?, ?, ?, ?)",
                (poll_id, quiz_id, chat_id, int(time.time())))
    conn.commit()
    conn.close()

def get_active_poll(poll_id: str) -> Optional[Dict[str, Any]]:
    conn = get_conn()
    cur = conn.cursor()
    cur.execute("SELECT * FROM active_polls WHERE poll_id = ?", (poll_id,))
    row = cur.fetchone()
    conn.close()
    if not row:
        return None
    return {"poll_id": row["poll_id"], "quiz_id": row["quiz_id"], "chat_id": row["chat_id"], "created_at": row["created_at"]}

def remove_active_poll(poll_id: str):
    conn = get_conn()
    cur = conn.cursor()
    cur.execute("DELETE FROM active_polls WHERE poll_id = ?", (poll_id,))
    conn.commit()
    conn.close()

# Poll answer tracking
def has_answered(poll_id: str, user_id: int) -> bool:
    conn = get_conn()
    cur = conn.cursor()
    cur.execute("SELECT counted FROM poll_answers WHERE poll_id = ? AND user_id = ?", (poll_id, user_id))
    row = cur.fetchone()
    conn.close()
    return row is not None

def record_answer(poll_id: str, user_id: int, counted: int = 0):
    conn = get_conn()
    cur = conn.cursor()
    cur.execute("INSERT OR REPLACE INTO poll_answers (poll_id, user_id, counted, answered_at) VALUES (?, ?, ?, ?)",
                (poll_id, user_id, counted, int(time.time())))
    conn.commit()
    conn.close()

def mark_answer_counted(poll_id: str, user_id: int):
    conn = get_conn()
    cur = conn.cursor()
    cur.execute("UPDATE poll_answers SET counted = 1 WHERE poll_id = ? AND user_id = ?", (poll_id, user_id))
    conn.commit()
    conn.close()

# Scores
def add_score(user_id: int, username: str, delta: int = 1):
    conn = get_conn()
    cur = conn.cursor()
    cur.execute("SELECT score FROM scores WHERE user_id = ?", (user_id,))
    row = cur.fetchone()
    if row:
        new_score = row["score"] + delta
        cur.execute("UPDATE scores SET score = ?, username = ?, updated_at = ? WHERE user_id = ?",
                    (new_score, username, int(time.time()), user_id))
    else:
        new_score = max(0, delta)
        cur.execute("INSERT INTO scores (user_id, username, score, updated_at) VALUES (?, ?, ?, ?)",
                    (user_id, username, max(0, new_score), int(time.time())))
    conn.commit()
    conn.close()
    return new_score

def get_top(n: int = 10) -> List[Dict[str, Any]]:
    conn = get_conn()
    cur = conn.cursor()
    cur.execute("SELECT user_id, username, score FROM scores ORDER BY score DESC, updated_at ASC LIMIT ?", (n,))
    rows = cur.fetchall()
    conn.close()
    return [{"user_id": r["user_id"], "username": r["username"], "score": r["score"]} for r in rows]
PY

cat > "$OUTDIR/admin.py" <<'PY'
# admin.py
# Admin ConversationHandler for adding quizzes.

from telegram import Update
from telegram.ext import ContextTypes, ConversationHandler, CommandHandler, MessageHandler, filters
from config import ADMIN_ID
import database

# Conversation states
Q_TEXT, Q_OPTIONS, Q_CORRECT = range(3)

async def addquiz_start(update: Update, context: ContextTypes.DEFAULT_TYPE):
    user = update.effective_user
    if user.id != ADMIN_ID:
        await update.message.reply_text("You are not authorized to use this command.")
        return ConversationHandler.END
    await update.message.reply_text("Please send the quiz question text.")
    return Q_TEXT

async def addquiz_question(update: Update, context: ContextTypes.DEFAULT_TYPE):
    context.user_data['question_text'] = update.message.text.strip()
    await update.message.reply_text(
        "Now send the options separated by a pipe `|` or a comma `,`.\nExample: Option A | Option B | Option C",
        parse_mode="Markdown"
    )
    return Q_OPTIONS

async def addquiz_options(update: Update, context: ContextTypes.DEFAULT_TYPE):
    raw = update.message.text.strip()
    if '|' in raw:
        parts = [p.strip() for p in raw.split('|') if p.strip()]
    else:
        parts = [p.strip() for p in raw.split(',') if p.strip()]
    if len(parts) < 2:
        await update.message.reply_text("Please provide at least 2 options.")
        return Q_OPTIONS
    context.user_data['options'] = parts
    out_lines = ["Received options:"]
    for i, opt in enumerate(parts):
        out_lines.append(f"{i}: {opt}")
    out_lines.append("Now reply with the index (zero-based) of the correct option (e.g., `0`).")
    await update.message.reply_text("\n".join(out_lines))
    return Q_CORRECT

async def addquiz_correct(update: Update, context: ContextTypes.DEFAULT_TYPE):
    txt = update.message.text.strip()
    try:
        idx = int(txt)
    except ValueError:
        await update.message.reply_text("Please send a valid integer index.")
        return Q_CORRECT
    options = context.user_data.get('options', [])
    if idx < 0 or idx >= len(options):
        await update.message.reply_text("Index out of range. Send a valid index.")
        return Q_CORRECT
    question = context.user_data.get('question_text', '')
    created_by = update.effective_user.username or str(update.effective_user.id)
    qid = database.add_quiz(question, options, idx, created_by)
    await update.message.reply_text(f"Quiz added with id {qid}.")
    context.user_data.clear()
    return ConversationHandler.END

async def addquiz_cancel(update: Update, context: ContextTypes.DEFAULT_TYPE):
    await update.message.reply_text("Add quiz cancelled.")
    context.user_data.clear()
    return ConversationHandler.END

addquiz_handler = ConversationHandler(
    entry_points=[CommandHandler("addquiz", addquiz_start)],
    states={
        Q_TEXT: [MessageHandler(filters.TEXT & ~filters.COMMAND, addquiz_question)],
        Q_OPTIONS: [MessageHandler(filters.TEXT & ~filters.COMMAND, addquiz_options)],
        Q_CORRECT: [MessageHandler(filters.TEXT & ~filters.COMMAND, addquiz_correct)],
    },
    fallbacks=[CommandHandler("cancel", addquiz_cancel)],
)
PY

cat > "$OUTDIR/quizzes.py" <<'PY'
# quizzes.py
# Quiz flow: send quiz polls sequentially with a timeout per question.

import asyncio
from telegram import Poll, Update
from telegram.ext import ContextTypes
import database

QUESTION_TIMEOUT = 10  # seconds per question

async def start_quiz_command(update: Update, context: ContextTypes.DEFAULT_TYPE):
    """Starts a quiz session in the current chat, sending all stored quizzes sequentially."""
    quizzes = database.get_all_quizzes()
    if not quizzes:
        await update.message.reply_text("No quizzes found. Admins can add quizzes with /addquiz.")
        return
    chat_id = update.effective_chat.id
    await update.message.reply_text(f"Starting quiz: {len(quizzes)} questions. You have {QUESTION_TIMEOUT}s per question.")
    for q in quizzes:
        try:
            message = await context.bot.send_poll(
                chat_id=chat_id,
                question=q["question"],
                options=q["options"],
                type=Poll.QUIZ,
                correct_option_id=q["correct_option"],
                is_anonymous=False,
                open_period=QUESTION_TIMEOUT
            )
        except Exception as e:
            await update.message.reply_text(f"Failed to send question {q['id']}: {e}")
            continue
        # store mapping poll_id -> quiz_id and chat_id
        poll_id = message.poll.id
        database.add_active_poll(poll_id, q["id"], chat_id)
        # wait for poll to close (open_period + small buffer)
        await asyncio.sleep(QUESTION_TIMEOUT + 1)
        # cleanup mapping (answers should have been handled)
        database.remove_active_poll(poll_id)
    await update.message.reply_text("Quiz session finished. Use /top to view the leaderboard.")
PY

cat > "$OUTDIR/bot.py" <<'PY'
# bot.py
# Main entrypoint for the Telegram QuizBot

import logging
from telegram import Update
from telegram.ext import ApplicationBuilder, CommandHandler, ContextTypes, PollAnswerHandler
import database
from config import BOT_TOKEN
import admin
import quizzes

# Setup logging
logging.basicConfig(
    format="%(asctime)s - %(name)s - %(levelname)s - %(message)s", level=logging.INFO
)
logger = logging.getLogger(__name__)

async def start_command(update: Update, context: ContextTypes.DEFAULT_TYPE):
    await update.message.reply_text("Hello! I'm QuizBot. Use /quiz to start a quiz or /top to see the leaderboard.")

async def top_command(update: Update, context: ContextTypes.DEFAULT_TYPE):
    top = database.get_top(10)
    if not top:
        await update.message.reply_text("No scores yet.")
        return
    lines = ["🏆 Leaderboard:"]
    for i, row in enumerate(top, start=1):
        uname = row["username"] or str(row["user_id"])
        lines.append(f"{i}. {uname}: {row['score']}")
    await update.message.reply_text("\n".join(lines))

# PollAnswer handler: triggered when a user answers a poll (non-anonymous)
async def poll_answer_handler(update: Update, context: ContextTypes.DEFAULT_TYPE):
    answer = update.poll_answer  # telegram.PollAnswer
    user = answer.user
    poll_id = answer.poll_id
    option_ids = answer.option_ids  # List[int]
    if not option_ids:
        return
    selected = option_ids[0]
    active = database.get_active_poll(poll_id)
    if not active:
        logger.info("Received answer for unknown poll_id %s", poll_id)
        return
    quiz = database.get_quiz_by_id(active["quiz_id"])
    if not quiz:
        logger.warning("No quiz record for id %s", active["quiz_id"])
        return
    # Prevent double counting
    if database.has_answered(poll_id, user.id):
        logger.info("User %s already answered poll %s; ignoring", user.id, poll_id)
        return
    database.record_answer(poll_id, user.id, counted=0)
    if selected == quiz["correct_option"]:
        username = user.username or (getattr(user, "full_name", None) or user.first_name or str(user.id))
        new_score = database.add_score(user.id, username, delta=1)
        database.mark_answer_counted(poll_id, user.id)
        try:
            await context.bot.send_message(active["chat_id"], f"✅ {username} answered correctly! (+1) Total: {new_score}")
        except Exception:
            logger.exception("Failed to send acknowledgement message.")
    else:
        try:
            username = user.username or user.first_name or str(user.id)
            await context.bot.send_message(active["chat_id"], f"❌ {username} answered incorrectly.")
        except Exception:
            logger.exception("Failed to send incorrect answer message.")

async def error_handler(update: object, context: ContextTypes.DEFAULT_TYPE):
    logger.exception("Exception while handling an update: %s", context.error)

def main():
    application = ApplicationBuilder().token(BOT_TOKEN).build()

    # Commands
    application.add_handler(CommandHandler("start", start_command))
    application.add_handler(CommandHandler("quiz", quizzes.start_quiz_command))
    application.add_handler(CommandHandler("top", top_command))

    # Admin add quiz conversation handler
    application.add_handler(admin.addquiz_handler)

    # Poll answer handler
    application.add_handler(PollAnswerHandler(poll_answer_handler))

    application.add_error_handler(error_handler)

    logger.info("Starting bot...")
    application.run_polling()

if __name__ == "__main__":
    main()
PY

cat > "$OUTDIR/README.md" <<'MD'
# Telegram QuizBot (Self-hosted)

This is a self-hosted Telegram QuizBot written in Python using python-telegram-bot v20. It uses native Telegram quiz polls, supports multiple questions, an admin-only quiz add command, a per-question timer, and a leaderboard stored in SQLite.

## Features
- Multiple questions from a SQLite database
- Timer per question (default 10s)
- Leaderboard via `/top`
- Admin-only `/addquiz` command to add quizzes
- Uses Telegram native polls (`quiz` type)
- Configuration via `.env`

## Files
- `bot.py` - main entrypoint
- `config.py` - reads `.env` (BOT_TOKEN, ADMIN_ID)
- `database.py` - SQLite helpers and schema
- `quizzes.py` - quiz flow and question sending
- `admin.py` - admin conversation to add quizzes
- `requirements.txt` - Python deps
- `.gitignore`
- `.env.example` - template for your environment variables

## Requirements
- Python 3.10+
- A Telegram Bot token (from @BotFather)
- ADMIN_ID (your Telegram user ID) set in `.env`

## Setup
1. Place the files in a project directory.
2. Create and activate a virtualenv:
   - python -m venv venv
   - source venv/bin/activate  # macOS / Linux
   - venv\Scripts\activate     # Windows
3. Install dependencies:
   - pip install -r requirements.txt
4. Copy `.env.example` to `.env` and fill in: