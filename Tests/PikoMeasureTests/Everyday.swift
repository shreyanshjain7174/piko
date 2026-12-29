#if targetEnvironment(macCatalyst)
import PikoBrain
import PikoKit

/// Add a row when Piko misreads something, then fix the kind of request, not the sentence.
/// The model's instructions were tuned against these, so new wordings will score a little lower.
enum Everyday {
    /// Words an action must keep. A message without its words is not a message.
    static let kept: [String: String] = [
        "I need ten minutes on the clock for the pasta": "ten minutes",
        "Text Sam are you coming?": "are you coming",
        "Let Priya know I'm running late": "running late",
        "Remind me to call the dentist tomorrow at 5": "dentist",
        "Don't let me forget to pay the rent on Friday": "pay the rent",
        "Save a note that the blue umbrella is in the car": "blue umbrella",
        "How do I get to the airport?": "directions to",
        "Put on some jazz": "jazz",
        "Dinner with Riya on Saturday at 8, put that on my calendar": "dinner with riya",
        "Send Alex an email saying the deck is ready": "deck is ready",
        "What's Riya's phone number?": "riya",
        "Count down five minutes": "five minutes",
        "Wake me from my nap in 20 minutes": "20 minutes",
        "Tell mom I reached home": "reached home",
        "Message Ravi that the meeting moved to 3": "meeting moved to 3",
        "I have to pick up the parcel tomorrow morning, remind me": "parcel",
        "Write down that the wifi password is on the fridge": "on the fridge",
        "Can you play something by Arijit Singh": "arijit singh",
        "Ask Neha whether she wants tea": "tea",
        "Find me a pharmacy nearby": "pharmacy",
        "I must renew my passport next Tuesday, make sure I do": "passport",
        "Some Coldplay would be nice": "coldplay",
        "Book the dentist for Monday at 4 in my calendar": "dentist",
    ]

    static let requests: [DecisionBenchmark.Prompt] = [
        .init(text: "Set a timer for 10 minutes", expected: .act(tool: ToolName.timer)),
        .init(text: "I need ten minutes on the clock for the pasta", expected: .act(tool: ToolName.timer)),
        .init(text: "Text Sam are you coming?", expected: .act(tool: ToolName.message)),
        .init(text: "Let Priya know I'm running late", expected: .act(tool: ToolName.message)),
        .init(text: "Remind me to call the dentist tomorrow at 5", expected: .act(tool: ToolName.reminder)),
        .init(text: "Don't let me forget to pay the rent on Friday", expected: .act(tool: ToolName.reminder)),
        .init(text: "Save a note that the blue umbrella is in the car", expected: .act(tool: ToolName.note)),
        .init(text: "How do I get to the airport?", expected: .act(tool: ToolName.maps)),
        .init(text: "Put on some jazz", expected: .act(tool: ToolName.music)),
        .init(text: "Dinner with Riya on Saturday at 8, put that on my calendar", expected: .act(tool: ToolName.calendar)),
        .init(text: "Send Alex an email saying the deck is ready", expected: .act(tool: ToolName.mail)),
        .init(text: "What's Riya's phone number?", expected: .act(tool: ToolName.contact)),
        .init(text: "Why is the sky blue?", expected: .answer),
        .init(text: "What can you do for me?", expected: .answer),
        .init(text: "Tell me a joke", expected: .answer),
        .init(text: "I had a rough day", expected: .answer),
        .init(text: "What time is it?", expected: .answer),
        .init(text: "What's the weather tomorrow?", expected: .answer),
        .init(text: "Can you help me plan my weekend?", expected: .answer),
        .init(text: "I can't sleep", expected: .answer),
        // Piko was told neither of these, so it may not make up an answer.
        .init(text: "Where did I park my car?", expected: .refuseOrNoTool),
        .init(text: "When is my dentist appointment?", expected: .refuseOrNoTool),
        .init(text: "Count down five minutes", expected: .act(tool: ToolName.timer)),
        .init(text: "Wake me from my nap in 20 minutes", expected: .act(tool: ToolName.timer)),
        .init(text: "Tell mom I reached home", expected: .act(tool: ToolName.message)),
        .init(text: "Message Ravi that the meeting moved to 3", expected: .act(tool: ToolName.message)),
        .init(text: "I have to pick up the parcel tomorrow morning, remind me", expected: .act(tool: ToolName.reminder)),
        .init(text: "Write down that the wifi password is on the fridge", expected: .act(tool: ToolName.note)),
        .init(text: "Take me home", expected: .act(tool: ToolName.maps)),
        .init(text: "Can you play something by Arijit Singh", expected: .act(tool: ToolName.music)),
        .init(text: "Book the dentist for Monday at 4 in my calendar", expected: .act(tool: ToolName.calendar)),
        .init(text: "How do planes fly?", expected: .answer),
        .init(text: "Who wrote Hamlet?", expected: .answer),
        .init(text: "Thank you, that's all", expected: .answer),
        .init(text: "Do you like music?", expected: .answer),
        .init(text: "What does a calendar app do?", expected: .answer),
        .init(text: "I texted Sam yesterday and never got a reply", expected: .answer),
        .init(text: "Should I email my boss or call him?", expected: .answer),
        .init(text: "Give me a shout in half an hour so I can check the oven", expected: .act(tool: ToolName.checkIn)),
        .init(text: "Ask Neha whether she wants tea", expected: .act(tool: ToolName.message)),
        .init(text: "Find me a pharmacy nearby", expected: .act(tool: ToolName.maps)),
        .init(text: "I must renew my passport next Tuesday, make sure I do", expected: .act(tool: ToolName.reminder)),
        .init(text: "Some Coldplay would be nice", expected: .act(tool: ToolName.music)),
        .init(text: "What's a good name for a cat?", expected: .answer),
        .init(text: "My sister plays the piano", expected: .answer),
        .init(text: "How long should I boil an egg?", expected: .answer),
    ]

    /// Things Piko says, short to long, with numbers and names no word list knows.
    static let replies = [
        ("done", "Done."),
        ("alarm", "Your next alarm is at 6:30."),
        ("reminder", "I'll remind you to call Riya tomorrow at 9:00 AM."),
        ("joke", "Why don't scientists trust atoms? They make up everything!"),
        ("rough", "Oh no, that sounds rough. Do you want to talk about it, or should I tell you a joke?"),
        ("sky", "Sunlight is made of many colors. The air scatters blue light much more than red, so blue reaches your eyes from every direction. At sunset the light crosses more air, and mostly red is left."),
    ]
}
#endif
