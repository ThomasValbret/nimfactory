import unittest
from src.app import format_greeting


class TestApp(unittest.TestCase):
    def test_greeting(self):
        self.assertEqual(format_greeting("World"), "Hello, World!")


if __name__ == "__main__":
    unittest.main()
