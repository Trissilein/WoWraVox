# WoW Forever API matrix

Measured 2026-11-09 with a temporary probe addon on WoW Forever 1.60.1 (build 70862, interface 16001), Human Paladin level 17. Retail = 12.1.5.

| Area | Forever result | Consequence for WoWraVox |
|---|---|---|
| Flavor key | `GetBuildInfo` toc `16001`; `WOW_PROJECT_ID` = 18 (not `MAINLINE` 1, not `CLASSIC` 2); `GetClassicExpansionLevel()` = 0 | Do not branch on `WOW_PROJECT_*`. Packaging selects the flavor through the TOC (`WoWraVox_Camelot.toc`). |
| Engine APIs | `C_UnitAuras`, `C_Spell`, `C_SpellBook`, `C_Item`, `C_VoiceChat.SpeakText`, `C_TTSSettings`, `C_EncodingUtil`, `C_Secrets`, `issecretvalue`, `securecallfunction`, `Settings`, `AddonCompartmentFrame` all present | Core (TTS, aura search, share, skin) runs unchanged. |
| Cooldown Manager | `C_CooldownViewer` + all four viewers + `CooldownViewerSettings` present and shown | CDM tracking and "Open CDM" stay enabled. |
| Specializations | Global `GetSpecialization` / `GetSpecializationInfo` are **nil**. `C_SpecializationInfo.GetSpecialization()` = 1, `GetSpecializationInfo(1)` = `1486, "Paladin"` (one pseudo spec per class), `GetNumSpecializations()` = 1 | `Profiles.GetCurrentSpecialization` now falls back to `C_SpecializationInfo`. Spec filter = class filter. |
| Talents | `C_ClassTalents.GetActiveConfigID` and `C_Traits` present (config 4378197) | Preset talent checks can run; no Forever data yet. |
| Spell IDs | Retail Bloodlust family (2825, 32182, 80353, 90355, 160452, 264667, 390386), Sated/Exhaustion (57724, 57723, 80354, 95809, 207610) and Shield-of-the-Righteous-era IDs resolve to `nil`. Paladin defensives 498, 642, 1022 and Shield Wall 871 resolve. | The spell database is progression-gated (expansion level 0). The Bloodlust starter rule is inert until Forever reaches TBC. Presets built on Retail IDs do not apply. |
| TTS | 12 voices | No change. |

Spell scan (IDs 1..1.8M, 32,445 valid names, stage "Classic Era-like"):

- No raid-wide Bloodlust/Heroism/Time Warp. `Heroism` (23682, 23689, 1213419, 1213420) are item-proc heals. `Bloodlust` (6742, 16170, 21049, 23951, 24185, 27689, 468408, 1222564) are NPC/boss attack-speed buffs. Only `1245940` (3 s cast, +40% haste) is unexplained. No Sated/Exhaustion pair: `Sated` 470085/1243845 are unrelated (1243845 = Sleeting Snow).
- Same ID as Retail and present: Power Infusion 10060, Innervate 29166, Fear Ward 6346, Blessing of Sacrifice 6940, Blessing of Protection 1022, Lay on Hands 633, Divine Protection 498, Divine Shield 642, Shield Wall 871, Last Stand 12975.
- Absent: Time Warp, Primal Rage, Netherwinds, Guardian Spirit, Tricks of the Trade, Misdirection. Pain Suppression exists only as a SoD rune (402004).
- `C_SpellBook.IsSpellKnown(id)` works and separates learned from merely existing spells (Divine Shield 642 = false at level 17).

Open: Forever progression stages change which spell IDs exist. Forever preset content has to be verified per stage.

## Combat tracking source priority

1. Prefer Blizzard's Cooldown Manager (CDM) for the tracked effect when it exposes a readable value for the same aura instance. For stack thresholds, prefer the freshly updated CDM counter. An older aura snapshot must not overwrite it or rearm the alert.
2. Fall back to readable player aura data when the matching CDM value is unavailable. Treat hidden or unreadable values as unknown.
3. For aura timing only, fall back to saved timing, then use cast time plus learned duration as an estimate when configured. Never estimate stack counts from casts.

Example: when the CDM counter for a seal echo changes from 2 to 3, announce the seal switch on that update and suppress duplicate announcements from subsequent reports for that threshold crossing. Verify in combat on the target client, since a visible UI value can still be unreadable to addons.

### Experimental Seal Echo preset

Forever Paladins at level 40 or higher with Unsealed Wrath selected can opt in by choosing **All Echoes (experimental)**. Exact stack observations take priority. If combat hides the count, the estimate requires a known baseline, a main-hand swing, physical hit feedback on the unchanged target, and a matching CDM Echo update. It is disabled in groups because the hit feedback does not identify the attacker. Unconfirmed swings or an uncertain Echo expiration can leave the estimate silent until the next readable baseline. After a seal change, the first matching hit starts the new Echo at one.

### Integration plan for count triggers

WoWraVox already separates aura timelines from spell cooldowns, charge gains, charge spends, and successful casts. Retail Holy Armaments uses one spell rule with a charge gain trigger. Echoes currently implement the three-stack condition in a preset-specific path.

1. Add an **Aura reaches N stacks** event to the existing aura rule editor and use the existing notification settings for its output. Keep it separate from time markers. Evaluate each watched aura independently; announce once when a known count crosses from below the threshold to at or above it. A snapshot already at the threshold establishes state without announcing. Re-arm when the same aura drops below the threshold, ends, or is replaced. Unknown readings leave the last confirmed state intact but cannot trigger an alert without a confirmed crossing for the same instance.
2. Keep charge gains and spends in spell rules. If a real use case needs **Spell reaches N charges**, offer it in the same style and reuse the threshold comparison only once there is a second consumer. The current Retail Holy Armaments rule continues to announce each recovered charge.
3. Make the Forever Paladin preset preconfigure **Aura reaches 3 stacks** and the spoken seal-switch prompt. Migrate the existing preset's trigger while retaining its saved text, voice and enabled state. Preserve the existing experimental opt-in. Keep Echo-specific inference in the preset, feed it into the same threshold evaluation with its source marked, and keep readable CDM or player aura counts authoritative. The manual seal switch is the only action that needs a prompt; auto-attack handles the next swing.
4. Before calling the experimental source reliable, retain one compact last-fight trace through subsequent log traffic and validate missed attacks, no-duplicate behavior at 3/3, seal switching, hidden counts and ambiguous hits. Check the Retail charge regression separately. The exact aura-stack rule can be developed with the existing test harnesses before the next live session.
