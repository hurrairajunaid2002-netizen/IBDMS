"""Run from ibdms_backend:  python -m unittest tests.test_chat_memory -v"""
import unittest
from datetime import datetime, timedelta
from unittest import mock

from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from config.database import Base
import models  # noqa: F401
from models.chat import ChatConversation, ChatMessage
from models.user import User
from controllers import assistant, chat_memory
from routes.chatbot_routes import ChatMessageSchema, chat_delete, chat_history, chat_new, chat_post


class ChatMemory(unittest.TestCase):
    def setUp(self):
        self.engine = create_engine("sqlite://")
        Base.metadata.create_all(self.engine)
        self.db = sessionmaker(bind=self.engine)()
        self.ali = self._user("Ali Khan", "ali@example.com")
        self.sara = self._user("Sara Ahmed", "sara@example.com")
        # No outside AI calls from tests.
        self._key, assistant.GROQ_API_KEY = assistant.GROQ_API_KEY, ""

    def tearDown(self):
        assistant.GROQ_API_KEY = self._key
        self.db.close()
        self.engine.dispose()

    def _user(self, name, email):
        user = User(full_name=name, email=email, phone_number="1", blood_group="A+")
        self.db.add(user)
        self.db.commit()
        return user.user_id

    def say(self, uid, text):
        return chat_post(ChatMessageSchema(message=text), self.db, uid)

    def history(self, uid):
        return chat_history(self.db, {"user_id": uid})

    def age(self, **delta):
        for row in self.db.query(ChatConversation):
            row.updated_at = datetime.utcnow() - timedelta(**delta)
        self.db.commit()

    def test_short_replies_without_a_chat_greet_by_name(self):
        for text in ("Okay", "Yes", "Why?", "Explain more"):
            chat_new(self.db, {"user_id": self.ali})
            reply = self.say(self.ali, text)
            self.assertTrue(reply["in_scope"], text)
            self.assertIn("Hello, Ali", reply["reply"], text)

    def test_short_replies_follow_the_conversation(self):
        first = self.say(self.ali, "What is blood?")
        okay = self.say(self.ali, "Okay")
        self.assertIn("Glad to help", okay["reply"])
        more = self.say(self.ali, "Explain more")
        self.assertTrue(more["in_scope"])
        self.assertNotEqual(more["reply"], first["reply"])
        self.assertEqual(chat_memory.load_context(self.db, self.ali)["topic"], "What is blood?")

    def test_each_user_has_separate_memory(self):
        self.say(self.ali, "What is blood?")
        self.assertEqual(self.history(self.sara)["messages"], [])
        self.assertIn("Hello, Sara", self.say(self.sara, "Okay")["reply"])
        chat_delete(self.db, {"user_id": self.sara})
        self.assertEqual(len(self.history(self.ali)["messages"]), 2)

    def test_account_replies_are_not_given_to_the_ai_model(self):
        self.say(self.ali, "Who am I?")
        context = chat_memory.load_context(self.db, self.ali)
        self.assertNotIn("Ali Khan", str(context["history"]))
        self.assertIn("Ali Khan", str(self.history(self.ali)["messages"]))

    def test_old_chat_is_offered_not_continued(self):
        self.say(self.ali, "What is blood?")
        self.age(hours=7)
        self.assertEqual(self.history(self.ali)["messages"], [])
        offer = self.say(self.ali, "Okay")
        self.assertIn("What is blood?", offer["reply"])
        self.assertTrue(self.say(self.ali, "Yes")["in_scope"])

    def test_new_chat_forgets_the_topic(self):
        self.say(self.ali, "What is blood?")
        chat_new(self.db, {"user_id": self.ali})
        self.assertIn("What would you like help with", self.say(self.ali, "Okay")["reply"])

    def test_blood_group_follow_up(self):
        self.say(self.ali, "Who can donate to A+?")
        self.assertIn("**B-** patient", self.say(self.ali, "What about B-?")["reply"])

    def test_chats_are_deleted_after_30_days(self):
        self.say(self.ali, "What is blood?")
        self.age(days=31)
        self.history(self.sara)
        self.assertEqual(self.db.query(ChatMessage).count(), 0)
        self.assertEqual(self.db.query(ChatConversation).count(), 0)

    def test_conversation_closes_naturally(self):
        replies = [self.say(self.ali, t)["reply"]
                   for t in ("What is blood?", "Okay", "No", "Okay", "Thanks")]
        self.assertIn("Glad to help", replies[1])
        self.assertIn("Ali", replies[2])
        self.assertNotIn("?", replies[2])            # closing makes no new offer
        self.assertIn("here when you need me", replies[3])
        self.assertNotIn("?", replies[4])
        self.assertEqual(len(set(replies)), 5)

    def test_yes_follows_the_offer(self):
        asked = []

        def model(key, messages, name):
            if "work out what a user means" in messages[0]["content"]:
                return None
            asked.append(messages[-1]["content"])
            return ("Blood carries oxygen. Would you like to hear about blood groups?"
                    if len(asked) == 1 else "There are eight main blood groups.")

        assistant.GROQ_API_KEY = "test"
        with mock.patch.object(assistant.rag_engine, "_call_groq", model):
            self.say(self.ali, "What is blood?")
            self.say(self.ali, "Okay")
            reply = self.say(self.ali, "Yes")
        self.assertIn('You offered: "Would you like to hear about blood groups?"', asked[-1])
        self.assertIn("eight main", reply["reply"])

    def test_same_question_twice_is_not_answered_identically(self):
        for question in ("What is blood?", "How do I request blood?"):
            first = self.say(self.ali, question)["reply"]
            self.assertNotEqual(self.say(self.ali, question)["reply"], first, question)

    def test_roman_urdu(self):
        self.assertIn("madad", self.say(self.ali, "theek hai")["reply"])
        self.assertIn("pooch", self.say(self.ali, "nahi shukriya")["reply"])
        asked = []

        def model(key, messages, name):
            asked.append(messages)
            return ("What is blood?" if "Translate" in messages[0]["content"]
                    else "Khoon aik fluid hai.")

        assistant.GROQ_API_KEY = "test"
        with mock.patch.object(assistant.rag_engine, "_call_groq", model):
            reply = self.say(self.sara, "khoon kya hai?")
        self.assertEqual(reply["reply"], "Khoon aik fluid hai.")
        self.assertIn("Reply in Roman Urdu", asked[-1][0]["content"])

    def test_typos_and_short_forms(self):
        self.say(self.ali, "What is blood?")
        self.say(self.ali, "okk")
        for text in ("yess", "what", "what are u doing"):
            self.assertTrue(self.say(self.ali, text)["in_scope"], text)
        self.assertIn("AI Health Assistant", self.say(self.sara, "what are u doing")["reply"])
        self.assertIn("Which part", self.say(self.ali, "what")["reply"])

    def test_no_declines_the_offer_without_goodbye(self):
        self.say(self.ali, "What is blood?")
        self.say(self.ali, "ok")
        reply = self.say(self.ali, "noo")["reply"]
        self.assertIn("No problem", reply)
        self.assertNotIn("Thank you for supporting", reply)

    def test_ai_reads_follow_ups(self):
        asked = []

        def model(key, messages, name):
            if "work out what a user means" in messages[0]["content"]:
                return "HEALTH: What do white blood cells do?"
            asked.append(messages[-1]["content"])
            return f"Answer number {len(asked)}."

        assistant.GROQ_API_KEY = "test"
        with mock.patch.object(assistant.rag_engine, "_call_groq", model):
            self.say(self.ali, "Explain blood components")
            self.say(self.ali, "Explain the second one")
        self.assertIn("white blood cells", asked[-1])

    def test_emergency_and_account_messages_skip_the_interpreter(self):
        self.say(self.ali, "What is blood?")
        with mock.patch.object(assistant.rag_engine, "interpret") as interpret:
            self.say(self.ali, "I have chest pain")
            self.say(self.ali, "Who am I?")
        interpret.assert_not_called()

    def test_asking_for_a_donor_gives_the_request_steps(self):
        for text in ("find me a donor", "I need A+ blood urgently", "can you get me blood"):
            chat_new(self.db, {"user_id": self.ali})
            self.assertIn("Request Blood", self.say(self.ali, text)["reply"], text)
        for text in ("tell me", "yes help me"):
            reply = self.say(self.ali, text)["reply"]
            self.assertNotIn("not sure what you mean", reply, text)
            self.assertNotIn("I can help you with", reply, text)
        self.assertNotIn("Requesting blood", self.say(self.sara, "I want to donate blood")["reply"])

    def test_ai_chooses_fixed_app_and_account_answers(self):
        labels = {"khoon dene wala dhoondo": "APP: request_blood",
                  "am i allowed to give again": "ACCOUNT: donor_status"}

        def model(key, messages, name):
            asked = messages[-1]["content"].split("NEW MESSAGE: ")
            return labels.get(asked[-1], "not a label")

        assistant.GROQ_API_KEY = "test"
        with mock.patch.object(assistant.rag_engine, "_call_groq", model):
            self.assertIn("Request Blood", self.say(self.ali, "khoon dene wala dhoondo")["reply"])
            self.assertIn("not enrolled", self.say(self.ali, "am i allowed to give again")["reply"])

    def test_donate_again_and_trust_factor_use_the_account(self):
        with mock.patch.object(assistant.rag_engine, "interpret") as interpret:
            for text in ("when am i allowed to donate again", "when can i donate"):
                self.assertIn("not enrolled", self.say(self.ali, text)["reply"], text)
            self.assertIn("no Trust Factor yet", self.say(self.ali, "what is my trust factor")["reply"])
        interpret.assert_not_called()
        self.assertIn("20%", self.say(self.sara, "how is the trust factor calculated")["reply"])

    def test_ai_cannot_dismiss_what_the_knowledge_base_covers(self):
        for label in ("UNCLEAR", "UNRELATED", "APP: about"):
            def model(key, messages, name, label=label):
                if "work out what a user means" in messages[0]["content"]:
                    return label
                return "SBTA is the Sindh Blood Transfusion Authority."

            assistant.GROQ_API_KEY = "test"
            with mock.patch.object(assistant.rag_engine, "_call_groq", model):
                chat_new(self.db, {"user_id": self.ali})
                self.assertIn("Sindh Blood", self.say(self.ali, "what is sbta ?")["reply"], label)

    def test_organisation_names(self):
        for text, expected in (("who is WHO", "World Health"), ("aabb", "AABB"), ("WHO", "World Health")):
            chat_new(self.db, {"user_id": self.ali})
            self.assertIn(expected, self.say(self.ali, text)["reply"], text)
        self.assertNotIn("World Health", self.say(self.sara, "who")["reply"])

    def test_visitors_are_not_saved(self):
        self.say(None, "What is blood?")
        self.assertEqual(self.db.query(ChatMessage).count(), 0)


if __name__ == "__main__":
    unittest.main()
