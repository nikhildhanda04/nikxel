# What's new in Nikxel

<!--
The app reads this file: it's What's new in the Nikxel window, and the tour that runs once
the first time someone opens Nikxel after updating (and again from Show me).
- Each update is a `## YYYY-MM-DD` heading, newest first.
- Each change under it is a `### Title`, then a short paragraph written to the user.
- `tour:` lines under a change are its tour, one step each, in order:
      tour: <section> | <title> | <text>
  The tour opens that section and points at it in the sidebar. Title and text are optional;
  without them the step shows the change's own title and paragraph. A new feature gets a
  step for each place and option the user should know; a fix usually gets none.
  Sections: home, chat, library, tasks, automations, people, activity, whatsnew, you, orgs (the list of organizations),
  meetings, whatsapp, connections, advanced, and the organization's org-home, org-chart,
  org-projects, org-roles, org-shared, org-connection, and meeting: a step shown inside the newest
  meeting summary, pointing at its Push to dashboard bar.
-->

## 2026-12-11

### Add your own tasks
Type a task into the new box at the top of Tasks, or tell chat "make a task to send Piyush the invoice by Friday". It shows up under Yours with the tasks from WhatsApp and meetings, and you tick it off the same way.
tour: tasks | Add your own tasks | Type a task here and it joins the ones from WhatsApp and meetings.

### Give a summary a file
The chat bar on a meeting summary has a + button now. Attach a PDF, Word file or image, then say what to do with it, like "add the pricing from this quote", and Nikxel updates the summary from it.

### Fewer permission prompts on the Mac
Nikxel no longer asks for Screen Recording again when it's already switched on in Settings.

### Screen recording turns off properly
A recording that went quiet could leave screen capture running after it ended, which kept the recording light on and made Netflix go black. It now stops with the recording.

### A failed update says why
If an update on the Mac doesn't finish, Nikxel tells you why once it's back, and tapping the card opens the update log. Opened from Downloads? It now says to move Nikxel to Applications first, since it can't update itself from there.

### Dock icon opens Nikxel
Clicking Nikxel in the Dock opens its window, and a window that turned blank reloads itself.

### Updating shows it's working
When you update, the "Updating…" card now stays up until Nikxel closes. On Windows an installing window with a progress bar shows while it swaps in the new version, and on the Mac a notification says Nikxel is updating and again when it's back.

### Recordings stop when the call does
A recording Nikxel started for a call, by itself or after you said Record, now stops about 20 seconds after the call ends. Sending a WhatsApp voice note no longer leaves Nikxel recording for hours. Closing the lid or putting the computer to sleep stops any recording too.

### Where each meeting came from
Every meeting in Library now has a tag saying where it came from: Google Meet, Zoom, a WhatsApp call, a phone or FaceTime call, or Recorded when you started it yourself. Meetings you already had are tagged from their transcripts. Search for a tag to find them, like "WhatsApp call".
tour: library | Where each meeting came from | Each meeting shows a tag for where it came from: Meet, a WhatsApp call, a phone call, and so on.

### Voice notes go to Notes
Recording a WhatsApp voice note used to land in Meetings as a "call". With no one on the other end, it's now saved under Notes and tagged Voice note.

### Titles keep | : / and ?
A name like "Acme | Kickoff" keeps its bar. Characters a file name can't hold are swapped for look-alikes instead of being dropped.

### Past chats by day
Chat's day picker is now one menu: Today, Yesterday, then every earlier day, with arrows to step through them.

## 2026-12-07

### Ask about your team
If you're an owner, or your role can read teammates' days, the chat now knows everyone in each of your organizations: their projects, the days they sent and their measured coding and computer time. Ask "who's working on what this week?" across all your organizations. People who haven't sent their days are named, with when they last did.
tour: chat | Ask about your team | Ask who's working on what, or how the week went, across every organization you're in.

### Send your day to the organization you pick
The Send bar on a day page has a dropdown when you're in more than one organization, so the day goes where you choose, not just to the one you opened last.

### Step through the library
An open summary has arrows at the top left and right of the tab bar, to go to the previous or next one without going back to the list.

## 2026-12-04

### Organizations, one list
You're one person in Nikxel: your meetings, notes, chat, calendar and mail from every email stay the same whatever you open. Organization in the sidebar lists the organizations you're in. Open one for its people, projects and settings, where you pick the email you use there and connect its ERP. Join or create another from the same list. Connections lists every email you've connected.
tour: orgs | Your organizations | Every organization you're in. Open one to see inside it, or join or create another.
tour: connections | Your emails | Every email you've connected, read for your calendar and mail.

### Push minutes: organization, then project
Push to dashboard on a meeting page now asks for the organization first, then a project in it.

### Signed out, said plainly
If an organization stops accepting this computer, its workspace says you were signed out, with Sign in again, instead of looking connected while nothing goes through. Remove a workspace and its organization forgets this computer too.

### Share a page as a link
Share on a meeting page now sends a link instead of a file, so it opens on any phone. Anyone with the link can read it; sharing the same page again updates the same link.

### Fixes
Names stay put when someone signs in again, so "Someone" and emails no longer show where a name should. Renaming a person on one meeting page renames them everywhere, so the People list shows them once. Find them lists ERP projects you manage or created, even with no tasks yet. Documents with their own look come as a PDF.

## 2026-12-03

### The chat makes documents
Ask me to make a SOW, proposal, letter or report (from a meeting summary, say) and I write it in full and hand it over as a file. Open it as a PDF or Word file from the card under my reply. Ask for changes and I rewrite the same file. Want it to look like another document, such as your company's brief? Point me at it and I'll match its colours and layout.
tour: chat | Documents from the chat | Ask for a SOW, proposal or letter. It comes back as a card you can open as a PDF or Word file.

### Your chat, kept by day
Today's conversation stays when you close and reopen the chat, and earlier days are a click away under the chat. Automations post their results here too, with suggested to-dos you can add to Tasks in one tap.
tour: chat | Kept by day | Earlier days sit under the chat, and your automations post here.

### Move ERP tasks from the chat
Ask "move my tasks to In Progress" and I list them and move them on your yes. If the ERP wants time logged or a merge request link first, I suggest them, ask, and log them before moving.

### Work apps
Sign in once to any web tool you use (a CRM, a tracker, another ERP) under Connections, and I can read it when you ask about it. I only read; nothing is clicked or typed.
tour: connections | Work apps | Add a CRM or tracker here, sign in once, and ask me about it in the chat.

### Profiles are yours
A profile is named after you now, with your organization shown beside it, instead of taking the organization's name.

### Fixes
Deleting a summary also removes its transcript and other files. Org chart: people without a name show their email instead of "Someone".

## 2026-12-02.3

### Clicks and typing never get stuck
Fixed a rare problem on Mac where, after a permissions prompt, clicks and typing stopped working everywhere until Nikxel was quit. The typing animation now only watches your keys, so nothing you do can wait on Nikxel.

## 2026-12-02.2

### Invite links open Nikxel
When someone sends you an invite to their organization, clicking the link now opens Nikxel and asks whether you want to join, with Join and Decline. If you don't have Nikxel yet, the link's page offers the download.

### The chat tells you why it can't see WhatsApp
If I can't read WhatsApp when you ask about it, I now say why (not connected, the WhatsApp window isn't running, or WhatsApp signed you out) and how to fix it, and still answer from the chats I logged today and yesterday.

## 2026-12-02.1

### A chat that looks things up for you
Ask about your own work, like your projects, commits, files or what's running, and I find it and check it myself instead of asking you to paste anything. I can read and look, but never change or delete your files, and I can't see your passwords or sign-ins.
tour: chat | Ask me anything | Ask about your projects or files and I'll look it up myself.

### Copy and paste in the chat
⌘C, ⌘V, ⌘A and ⌘Z work in the chat now. Hover over an answer to copy it, and press ↑ to bring back your last question.

## 2026-12-02

### Mute from the recording button
While I'm recording, the mic button sits right inside **Stop recording**, on its right. Click it to mute or unmute your mic.

## 2026-12-01.2

### Ticking a task feels like finishing it
Tick a task in **Tasks** and it's struck through, then rolls into **Done**.
tour: tasks | Tick it off | Tick a task and watch it go into Done.

### WhatsApp tasks tick themselves
When a chat shows a task is done, like you saying “sent it” or them saying “got it”, I tick it for you.

### Only real to-dos from your chats
I only add a task when someone asks you for something specific: to send, fix, book, pay or decide something. Calls, “reply to them”, links to look at and asks meant for someone else stay out.

### Tidier pages
Suggested automations and the tasks list look right again.

## 2026-12-01.1

### Lighter while you work
I check your WhatsApp chats for tasks every 10 minutes instead of every 2, and my background work (meeting notes, chat tasks, replies) gives way to your other apps.

### Less space on your disk
I delete a call's audio as soon as it's transcribed, and keep only the transcript and notes. Recordings left over from before are cleared too, along with the leftover copies and caches of the Chrome I use for WhatsApp.

### Clearer messages when you're offline
If I can't reach the AI, the chat says so in plain words instead of showing an error log.

## 2026-11-30.4

### Tasks from your WhatsApp chats
When someone asks you for something in any chat, like “can you send the deck by Friday?”, I add it to **Tasks**, marked with who asked, and to Google Tasks. This works with auto-replies on or off. Turn it off in WhatsApp → **Tasks from chats**.
tour: tasks | Asks from your chats | Things people ask you for on WhatsApp show up here, with who asked.
tour: whatsapp | Tasks from chats | Switch this off if you'd rather I didn't pick up tasks from your chats.

### Tick a task once
Ticking a task in a meeting's notes ticks it in **Tasks**, and ticking it in Tasks ticks it in the notes.

### Back-to-back calls are recorded
A call that starts while I'm still writing up the last one is recorded now. Before, I said I was recording when I wasn't.

### Nikxel on Windows is lighter
I no longer watch every mouse movement on your PC, I check for coding agents and your projects less often, and I close windows I'm not using. Your computer should feel smoother with me running.

## 2026-11-30.3

### Ask me anything about Nikxel
Where's my transcript? Can I delete a profile? Can you reply only during meetings? Ask in Chat and I look it up in Nikxel itself, every screen, setting and file, then tell you exactly where to go.
tour: chat | Ask me about Nikxel | Ask how to do anything in Nikxel, or where something is. I look it up and point you to the spot.

### Nikxel updates itself
If you installed me from the .dmg or the .exe, I now check for new versions and update in place: press Update in the sidebar when it appears, and I restart on the new version.

## 2026-11-30.2

### Profiles for each of your companies
Work for more than one company? A profile keeps one Google account, one ERP and one organization together. Pick the profile at the top of the sidebar, or from **Profile** in the menu bar, and everything I do for the organization, your ERP and your mail follows it. Your meetings and days stay the same. **Add profile…** walks you through a name, a Google account, an ERP and an organization. Connections lists every account I'm signed in to, each with **Disconnect**. Assign and Send now name the profile and organization they go to.
tour: connections | Your profiles | Every Google account, ERP and profile is listed here. Disconnect one, add a profile, or switch from the Profile menu at the top of the sidebar.

## 2026-11-30

### I tell you when there's an update
I check for a new version on my own now, a minute after I start and every few hours after that. When there is one, **Update available** shows at the bottom of the sidebar with how many changes are waiting. Click it to update and restart, whenever suits you.

### Connect Google in one click, for everyone
Connect Google is now a single click on every computer, with no Google Cloud setup. If you set up your own Google client before, connect once more and that's it.

## 2026-11-27.3

### Push a meeting to your dashboard in one click
Every meeting page has **Push to dashboard** at the top. I pick the project I think the meeting is from: one named in the minutes, or where this meeting went last time. If I'm wrong, choose another from the list beside it. One click sends it, without the client summary or transcript, and the page shows where it went. **See what's sent** shows exactly what leaves your computer.
tour: library | Your meetings | Every meeting summary is here. Open one and Push to dashboard is near the top.
tour: meeting | Push to dashboard | I picked the project I think this meeting is from. Wrong? Choose another from the list. Then one click pushes it to that project on your dashboard.

## 2026-11-27.2

### Give me documents to read
Drop a document or image on Chat, or press **+** beside the box, and I read it right here on your computer: PDF, Word, text, and the words in a picture. Ask about it, or use it to set something up. It stays part of that chat.
tour: chat | Drop a file here | Drag a PDF, Word file or image onto the chat, or press + beside the box. I read it on your computer, then answer from it.

### Automations that follow your format
An automation can keep a file to follow every time, like your SOP format. Say it in Chat with the file attached (“after every client meeting, write an SOP in this format”), or attach it under **Files it follows** when you edit an automation. It can be for some meetings only: I check each one and skip the rest. If I skipped one you wanted, choose **Run on…** and pick the meeting. **Copy** under a run puts its text on your clipboard.
tour: automations | Files it follows | Edit an automation and attach a file under Files it follows: a template or SOP format I use every time it runs.
tour: automations | Run on… | Next to an automation for meetings, Run on… lets you pick any meeting, even one it skipped. Copy under a run takes its text.

### Reminders that really happen
Say “remind me tomorrow morning to send the deck” in Chat and I add it to Automations as a one-time automation. It runs once, then switches itself off. You can make one yourself too: pick **Once, on a day** when you set when it runs. If your computer is asleep then, it runs as soon as you're back.
tour: chat | Ask me to remind you | Say “remind me tomorrow at 10 to call Vikas”. I tell you exactly when, and it's added to Automations.
tour: automations | One-time automations | Reminders show here as Temporary. After they run they say Done and switch off. Choose Once, on a day to make your own.

### Bubbles wait for you
The day summary, reminders and questions no longer fade while you're away from your computer. They wait until you're back, and one arriving while another is up waits its turn instead of being lost.

### Several organizations, like Slack workspaces
You can be in more than one organization. Under Organizations in the sidebar, pick one to open it. Inside, the name at the top switches between them, and **+** starts or joins another. Each has its own people, roles and projects, and what you send goes only to the one you're in.
tour: org-home | Switch organizations | The name at the top of this sidebar switches between your organizations. Press + beside it to start a new one or join with an invite link.
tour: org-connection | Organizations | Every organization you're in and your role in each. Switch here, rename one you own, or leave one.

### Roles you design
Owners can make their own roles and choose what each can do: invite people, change roles, see every project, read teammates' days, and see every project in chat. Rename or delete them, or add one like “Project lead”. Nobody can give a role more than their own role has. The owner can also hand the organization over: open someone in the Org chart and choose **Make owner**.
tour: org-roles | Roles you design | Tick what each role can do, rename it, or add a new one at the bottom. Changes apply right away.
tour: org-chart | Hand over or promote | Drag people between levels to change their role. Open someone to make them the owner.

### Your ERP projects, in one click
Organization → Projects can bring in the ERP projects where you have a task or gave someone one. You see the list and untick any before anything is sent.
tour: org-projects | Bring in your ERP projects | Choose Find them under Bring in your ERP projects. Untick any you don't want, then add the rest.

### Your avatar, head to toe
An avatar made from your photo is now drawn full body, legs and shoes included, in my style.

## 2026-11-27

### Edit summary templates right here
Recording & notes → Templates → **Edit…** opens your templates in this window. Untick sections you don't need, set the length and tone, add a section of your own, or switch to **Write it** and type it out. **New…** starts one from scratch or from a copy.
tour: meetings | Summary templates | Under Templates, choose Edit… to change how your minutes are written, or New… to make one for a kind of meeting.

### Connect any ERP
Connections → ERP now asks for your ERP's web address. Type it, choose **Open sign-in**, and log in in the window that opens; I keep the login and close the window. You can change the address or disconnect there too.
tour: connections | Your ERP | Under ERP, type your ERP's address and choose Open sign-in. Change or disconnect it here any time.

## 2026-11-26

### What's new, right here
tour: whatsnew
Every update now lists what it added in this section. Choose **Show me** under an update to see its tour again.

### Chat works with your ERP
tour: chat
Ask “what's pending for Aarib?” and I read the open tasks in Forklyft ERP right then. Say “draft a task for …” and I make it, with the assignee and reviewer you name, then open it for you to check.

### Automations can check ERP tasks
tour: automations
An automation like “every morning, nudge developers about pending tasks” now reads the real open tasks, who they're for and when they're due, instead of guessing from notes.

### Your organization, from the app
Organization in the sidebar is your team's side of Nikxel: who's in it, its projects, roles, and everything you've shared, right in this window.
tour: org-home | Your organization | Your team's side of Nikxel. The overview shows how many people and projects there are, and exactly what can leave your computer.
tour: org-chart | Org chart | Everyone by level. Drag people between levels to change their role, or onto a project to add them. Click anyone for the details.
tour: org-projects | Projects | The projects you're on. Open one to read what your teammates shared to it, day by day.
tour: org-roles | Roles | What each role can do. Owners tick, rename or add roles; changes apply right away.
tour: org-shared | Shared by me | Every meeting and day you've sent to the team. Unshare anything here.
tour: org-connection | Connection | How this computer is linked to your organization. Disconnect to stop sharing from here, or leave.

### Regenerated summaries open here
A summary you regenerate from Recording & notes now opens in this window, not in your browser.

### Renaming a summary finishes
Naming a summary no longer gets stuck on “Renaming…”. Older summaries pick up the fix the next time Nikxel starts.

## 2026-11-25

### The Nikxel window
tour: home
Everything from the menu bar now lives here: Home, your Library of summaries, Chat, Tasks, People and every setting.

### Chat opens your summaries
tour: library
Ask “open my last meeting” and it opens here in a tab, ready to read, share, edit or rename.

### Gmail in chat
Chat can search your inbox, draft replies and tidy labels. It never sends anything unless you say “send it”.
