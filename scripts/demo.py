#!/usr/bin/env python3
"""Uydurma kayıtlardan bir deneme arşivi yazar; tanıtım görselleri ve arayüz denemeleri içindir.

Kullanım: scripts/demo.py <klasör>, sonra SHITSUJI_HOME=<klasör> ile aç. Kişiler ve konuşmalar gerçek değildir.
"""
import json, random, sys, uuid
from datetime import datetime, timedelta
from pathlib import Path

root = Path(sys.argv[1]); random.seed(4)
NAMES = {"me": "Deniz", "s1": "Mia", "s2": "Leo", "s3": "Priya", "s4": "Zorblax"}
uid = lambda s: str(uuid.uuid5(uuid.NAMESPACE_URL, "shitsuji-demo/" + s)).upper()

def words(text, start, pace=1.9):
    out, t = [], start
    for w in text.split():
        d = max(0.16, len(w) / 6.2 / pace)
        out.append({"t": " " + w, "s": round(t, 2), "e": round(t + d, 2), "p": 0.95}); t += d + 0.03
    return out, t

def write(key, title, project, date, dur, lines, gist, chapters=(), decisions=(), actions=(), questions=()):
    d = root / "recordings" / uid(key); d.mkdir(parents=True, exist_ok=True)
    used = [k for k in NAMES if any(l[0] == k for l in lines)]
    utt = [{"id": i + 1, "speaker": s, "channel": "mic" if s == "me" else "system", "words": w} for i, (s, w) in enumerate(lines)]
    n = int(dur * 2) + 1; mic, system = [0] * n, [0] * n
    for u in utt:
        a, b = u["words"][0]["s"], u["words"][-1]["e"]; loud = random.randint(150, 235)
        for i in range(int(a * 2), min(n, int(b * 2) + 1)): (mic if u["speaker"] == "me" else system)[i] = max(60, loud - random.randint(0, 60))
    point = lambda key, x: {"id": uid(key + x[0]), "text": x[0], "evidence": x[1], **({"owner": x[2]} if len(x) > 2 and x[2] else {}), **({"due": x[3]} if len(x) > 3 and x[3] else {}), **({"done": True} if len(x) > 4 else {})}
    dump = lambda f, v: (d / f).write_text(json.dumps(v, ensure_ascii=False))
    dump("record.json", {"id": uid(key), "title": title, "named": True, "date": date.strftime("%Y-%m-%dT%H:%M:%SZ"), "duration": dur, "stage": "done", "notes": [], "room": False, "imported": True, "project": project})
    dump("transcript.json", {"language": "en", "engine": "demo", "speakers": [{"id": k, "name": NAMES[k]} for k in used], "utterances": utt})
    dump("profile.json", {"mic": mic, "system": system})
    dump("summary.json", {"title": title, "gist": gist, "engine": "demo", "chapters": [{"id": uid(key + c[0]), "title": c[0], "gist": c[1], "from": c[2]} for c in chapters],
                          "decisions": [point(key, x) for x in decisions], "actions": [point(key, x) for x in actions], "questions": [point(key, x) for x in questions]})

MAIN = """
me|Okay, let's start, we only have thirty minutes. One item today: the invasion. Zorblax, the floor is yours.
s4|Thank you. We have travelled four thousand light years, and we are here to take over the planet.
s1|Great. Are you already in our system as a vendor?
s4|We have conquered eleven civilisations.
s1|Lovely, that goes under references. I still need the form.
s2|What's the timeline? We're in a change freeze until January.
s4|We were planning on Tuesday.
s2|Nobody goes live in the last week of December. I can offer you mid February.
s3|Did anyone review the surrender document?
s4|We asked your two wisest machines. ChatGPT wrote it and offered to turn it into slides. Claude wrote it too, but gently asked what we were hoping to feel afterwards.
me|And?
s4|The slides are excellent. Half the fleet is now in therapy.
s3|There's also a cost issue. Trump wants a tariff on everything that comes from outside the planet, and technically an invasion is an import.
s4|How much?
s3|Twenty-five percent, per ship.
s4|That was not in the business case. I have to go back to my board.
s2|Could you assemble the invasion here? Then it counts as domestic.
s4|You would build the ships that conquer you?
s2|Depends. Is there a tax credit?
me|Let's take that offline. How did you find us, by the way?
s4|We have listened to every meeting on Earth for forty years. You all keep asking whether you can be heard. We thought it was a prayer.
s1|Wait, so you're listening to this one too?
s4|No. This is the only one we could not find. We had to ask for an invite.
me|Ah, yes. It's recorded on my laptop, it doesn't go anywhere.
s4|That is the first sign of intelligent life we have seen here.
me|I'll put that in the minutes. So: nothing before mid February, Mia sends the vendor form, Zorblax checks the tariff with the board, and Leo looks into local assembly. Anything else?
s4|One thing. Who is in charge of Earth? We need a signature.
s1|Yeah, that one has been open for a while.
"""
lines, t = [], 1.2
for l in MAIN.strip().splitlines():
    s, text = l.split("|"); w, t = words(text, t); lines.append((s, w)); t += random.uniform(0.3, 1.1)
now = datetime(2026, 12, 28, 13, 30)
write("invasion", "Invasion of Earth, kickoff", "Earth takeover", now, round(t + 2, 1), lines,
      "The invasion moves to mid February because of the change freeze. The aliens still need a vendor form, and the tariff was not in their business case.",
      [("Vendor onboarding", "Eleven conquered civilisations count as references, but the form is still missing.", 1), ("Surrender document", "ChatGPT made slides. Claude asked how they would feel afterwards.", 9), ("Tariff", "An invasion counts as an import. Assembling it locally might help.", 13), ("How they found us", "They have listened to our meetings for forty years. This one stayed on a laptop.", 20)],
      [("No invasion before mid February", [8, 6, 26]), ("This meeting stays on the laptop", [24, 25])],
      [("Send the aliens the vendor form", [5, 3, 26], "Mia"), ("Take the 25% tariff back to the board", [16, 13, 15], "Zorblax"), ("Check if the invasion can be assembled locally", [17, 19, 26], "Leo")],
      [("Who is in charge of Earth?", [27, 28])])

POOL = {
    "invasion": "The form asks for a country and there is no field for a galaxy. Choosing Other opens a ticket. Their reference customers are all extinct. Security wants to know if the mothership has two factor authentication. They read our terms and conditions to the end and nobody has ever done that before.",
    "ai": "Last year the slide also said next year. OpenAI says soon and Anthropic says soon but carefully. We asked for a model that shares our values and it asked which ones. Four of us could not agree on one pizza. The benchmark went up and nobody knows what it measures. The chart that explains the model names needs a name.",
    "robot": "It finished the report in four seconds and then waited three weeks for approval. It asked who reads the report. Nobody answered. It sent the summary before the meeting started and the summary was correct. It marked our weekly sync as a duplicate. It wants to know why we call it a quick question.",
}
def talk(topic, dur, who, long, own=()):
    pool, out, t = POOL[topic].split(". "), [], 3.0
    while t < dur - 20:
        s = random.choices(who, weights=[3, 4, 2, 2, 1][:len(who)])[0]
        if out and s == out[-1][0]: s = random.choice([x for x in who if x != s])
        d = random.choice(long) * random.uniform(0.6, 1.5); text = (random.choice(pool).strip(". ") + ".").split()
        d = min(d, dur - t - 5); out.append((s, [{"t": " " + w, "s": round(t + d * i / len(text), 2), "e": round(t + d * (i + 1) / len(text), 2), "p": 0.95} for i, w in enumerate(text)])); t += d + random.uniform(1, 9)
    # Kayda özel cümleler bir kez geçer; aramada tekrar görünmez.
    for i, line in enumerate(own):
        s, w = out[len(out) * (i + 1) // (len(own) + 1)]; a, d, text = w[0]["s"], w[-1]["e"] - w[0]["s"], line.split()
        w[:] = [{"t": " " + x, "s": round(a + d * j / len(text), 2), "e": round(a + d * (j + 1) / len(text), 2), "p": 0.95} for j, x in enumerate(text)]
    return out

OWN = {
    "intern": ["It asked who is in charge of approving the report. Three people pointed at each other."],
    "agi": ["Who will be in charge once it is smarter than us? Same as today, whoever owns the calendar invite."],
    "before": ["They landed in 1962 and asked who was in charge. We put them on hold.", "They are still being transferred."],
}
REST = [
    ("intern", "The AI intern's first review", "AI intern", 3, 41, "robot", ["me", "s1", "s3"], [40, 90, 200], "It wrote the report in four seconds, then waited three weeks for our approval. We found the bottleneck.", [("Humans get deadlines too", [1])], [("Find out who actually reads the report", [2], "Mia", "end of month")]),
    ("agi", "AGI roadmap, yearly review", "AI committee", 5, 63, "ai", ["me", "s2", "s1", "s3"], [20, 45, 160, 260], "AGI is one year away, same as last year. We are keeping the slide.", [("Keep the slide, change the year", [1])], [("Change the year on the slide", [1], "Leo", "every January")]),
    ("form", "Vendor form, second attempt", "Earth takeover", 8, 34, "invasion", ["s1", "me", "s4"], [60, 140, 240], "The form has no field for a galaxy. They picked Other, which opened a ticket.", [("References must include one surviving customer", [4])], [("Add a galaxy field to the form", [1], "Mia", "next quarter")]),
    ("values", "Teaching AI human values", "AI committee", 12, 88, "ai", ["me", "s3", "s4", "s2"], [30, 120, 280], "The model is ready to follow our values. It asked which ones, and then lunch took two hours because we couldn't agree on a pizza.", [("Start with the pizza", [4])], [("Agree on one human value", [3], "Priya", "no date yet")]),
    ("sync", "The meeting that was a summary", "AI intern", 16, 12, "robot", ["s2", "me", "s3"], [12, 25, 60], "The AI intern sent the summary before we started. It was correct, so we spent the time discussing that.", [("The weekly sync is now a file", [4])], []),
    ("before", "Why the last invasion failed", "Earth takeover", 20, 52, "invasion", ["s4", "me", "s2"], [15, 60, 130], "They landed in 1962 and asked for whoever was in charge. They are still being transferred.", [("Next time, send an email first", [3])], [("Take the 1962 delegation off hold", [3], "Deniz", None, 1)]),
    ("names", "Naming the new model", "AI committee", 26, 74, "ai", ["me", "s2", "s3", "s1"], [15, 35, 80, 210], "Final is taken, and Final 2 is older than Final. We need a chart to explain it.", [], [("Name the chart", [6], "Leo", "Friday")]),
]
for key, title, project, ago, minutes, topic, who, long, gist, dec, act in REST:
    write(key, title, project, now - timedelta(days=ago, hours=random.randint(0, 5)), minutes * 60, talk(topic, minutes * 60, who, long, OWN.get(key, ())), gist, [], dec, act)
print("yazıldı:", root, len(REST) + 1, "kayıt; ana kayıt", uid("invasion"))
