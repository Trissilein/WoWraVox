# WoWraVox

**Never miss the moment that matters.** WoWraVox tells you by voice, on-screen text and sound what happens to your character and when your abilities are ready again, so you can keep your eyes on the fight.

## Why it exists

It started as a small announcer for big raid buffs and defensive cooldowns. It grew into a general notification system for auras, trinkets and cooldowns, built around one idea: tell the player clearly what happens to *them*, without clutter and without having to watch icons.

## What it does

- **Auras:** announces buffs and debuffs on you when they start and when they end: a buff that comes in, a buff that runs out. Works for any aura you pick, such as procs, defensives, potions or raid buffs.
- **Cooldowns and items:** tells you when a trinket or other equipped item, a spell or a returning charge is ready again. Trinket rules can follow the slot, so swapping trinkets needs no new rule.
- **Timeline:** set announcements at the start, end or intermediate points of an aura or cooldown. Choose percentages or seconds and fine-tune individual spells in a group.
- **Session recorder:** record casts, aura changes and cooldown starts with the record button or /wvrec. Use recorded effects to build aura groups.
- **Voice:** speaks with the built-in WoW Text-to-Speech. Voice, speed and volume are set per rule.
- **On-screen text:** customise the font, size, colour, position and animation of each message, including a pulsing glow.
- **Sounds:** play a short sound or a spoken category word, also for effects the game hides from addons in combat.
- **Profiles:** keep separate settings per character and per specialization.
- **Aura learning:** observe a custom aura for 20 seconds, review cast and aura IDs, and check whether Blizzard's Cooldown Manager tracks it. Color-coded trigger rows explain tracking status; tracked effects open CDM settings, while eligible untracked effects offer a setup prompt. Add a candidate ID explicitly. For effects hidden in combat, Tracked Buffs or Tracked Bars can provide another detection path; category sounds and an in-combat check help confirm the setup.
- **Self-Improvement:** opt in to learn consistent spell timings as you play. Confirmed timings can help when live values are unavailable. The learning overview shows new measurements, confirmed timings and fallback outcomes by session.
- **Aura presets (Retail):** choose effects for your class and specialization, or buffs received from other players, under **Add rule → Aura**. Nothing is preselected. You can combine selected effects with your own spell IDs and customize their announcements.
- **Easy setup:** find spells by name or ID, test sounds, preview on-screen text, and open the settings from the addon compartment, Titan Panel or any LibDataBroker display.

## How it works

1. Open the settings with `/wowravox` (or `/wvr`).
2. Add a rule: an aura, an equipped item or a spell cooldown.
3. Choose what you want to hear and see when it starts, ends or becomes ready.

On Retail, new profiles start with a ready-made Bloodlust rule and trinket rules. On WoW Forever they start with the trinket rules, because the game has no raid-wide Bloodlust effect yet.

## Good to know

- World of Warcraft Retail and WoW Forever (beta, one package for both). The interface is available in English and German.
- Settings and learned timings stay on your machine.
- What is new in each version is listed in the changelog of the file on this page.

## Install

Use the Wago or CurseForge app, WowUp, or download the ZIP from the [latest release](https://github.com/Trissilein/WoWraVox/releases/latest) and extract the `WoWraVox` folder into `Interface/AddOns` (`_retail_` or `_forever_`). In WowUp, **Get Addons → Install from URL** with `https://github.com/Trissilein/WoWraVox` also follows tagged releases.

## Links

- Source code and issues: https://github.com/Trissilein/WoWraVox
- Report a bug: https://github.com/Trissilein/WoWraVox/issues
