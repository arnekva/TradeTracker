# Trade Tracker

A WoW Forever addon that shows a small window listing everyone you've traded recently, oldest first.
Made for handing out food and water in a raid without trading the same player twice.

- Class-colored names, marked **Completed** or **Cancelled**, with how long ago
- Orange **x2**/**x3** when you've completed more than one trade with the same player
- Click a name to target that player
- The row of your current target glows gold, so you see you already traded them
- Only visible while there are trades in the list
- Time window set in **Options > AddOns > Trade Tracker** (5 minutes by default)
- Movable window; position and list are saved

## Commands
- `/trt`: show/hide the window
- `/trt clear`: empty the list
- `/trt reset`: move the window back to the middle

During combat the list is frozen (Blizzard locks targeting buttons in combat) and catches up afterwards.

## Install
Copy the `TradeTracker` folder into `World of Warcraft\_forever_\Interface\AddOns`.
