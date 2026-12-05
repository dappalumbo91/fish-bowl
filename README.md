# Fish bowl

A small information ecology. The program is the physics of a tank. Organisms are bounded processes that stay allocated only while they can pay rent.

Rent is not a fitness score. An organism spends credits to read a window of a stream. It earns credits only when its own model predicts that window better than persistence. Entropy takes a cut every tick. At zero credits the slot is reclaimed. Copies are made only when a parent can pay a seed budget into a free slot, and the copy is imperfect.

## Run

From this folder:

```
zig build run
```

The server listens on [http://127.0.0.1:8742/](http://127.0.0.1:8742/). Close the window and the tank keeps running. Attach again by opening that address.

```
zig build test
zig build run -- --headless --ticks 2500 --seed 42
```

`--no-browser` skips opening a window. `--port 9000` changes the port.

## What you are watching

Three niches sit in the water: weather (a slow seasonal carrier plus a faster period-3 wave), language, and a dataset that is a 3-weight line plus an x0·x1 term. The product coefficient flips when the regime flips. Language is `feeds/language.txt`, an excerpt of Alice's Adventures in Wonderland (Lewis Carroll, public domain), folded into 32 symbols: letters, a space, a digit, an apostrophe, and punctuation. The tank reads that file in order. Drop in another plain-text file under the same name to change the book. The old peaked token stream is used only when that file is missing, or when the live arXiv valve is on. Color families are lineages. The dot on each body is the diet it last ate. A glow means the last meal compressed. Dim bodies are dormant. Pale lines are parent and child. Green lines are someone reading someone else's packet.

The microscope (click a body) shows the codon tape. Bright bases are inside a start/stop frame. Dim bases are junk and can take mutations without changing the phenotype.

The Query button on the bowl opens a window. Double-click a body to open it on that fish. Ask folds your line into the same 32 symbols as the book. The reply says how often the strongest stored next letter was right, how often any stored next letter was right, and how often the two-letter reader was right. It lists the successors of the letters in that line, strongest first. `~` stands for a space. The continuation uses each remembered pair once and stops when the next step would repeat. A gene that emits one letter for the whole line is labeled, so a run of spaces is not a blank row. The reply log scrolls. That read changes nothing. Score makes that one body pay a language parse for the line. It earns only when the language gene it actually expresses beats persistence on those letters. A verified law can still write a codon through the same treat path as a meal from the book. A wrong line mints nothing.

Each symbol also keeps up to four next letters, with a count for each. A new letter joins that list only when a weak one decays out, so one word does not erase the others. The pair gene still reads the single last letter. The third symbol gene reads the strongest remembered letter. That same gene reads the two letters before the guess only after that reader beats the strongest-letter law on the unread half of a window. The two-letter table is not a codon and is not in the checkpoint. `POST /api/lang` with `{"op":"report"}`, `{"op":"ask","text":"...","n":4}`, `{"op":"score","text":"...","n":4}`, or `{"op":"refine","n":4,"at":800}` reads several bodies at once. Score and refine charge a parse only for bodies that express a symbol, pair, or symbol-mix gene. Refine uses 24 symbols of the book at `at`.

A body with two or more predict codons also carries one attention head. The head tokenizes the window it just paid for (weather and dataset values in 32 bins, arXiv symbols as they are) and mixes the last 16 samples. Offspring inherit those weights. Birth mutation kicks a few of them. Each window nudges them by the forecast error. The meal is paid from the head only when that forecast beats persistence, and only on some meals until the head's own record is better than the gene predictor. A white ring inside a body means the last meal used the head. The microscope says whether the head is on.

A body also keeps a law distilled from what it read. Weather stores a lag. The dataset stores a 3-weight fit solved on the first half of the table. arXiv stores the token mode of the first half of the packet. A treat is minted only when that law predicts the other half, or the next window. The same margin pays more on arXiv. A wrong law pays nothing, and the ordinary meal is still only for beating persistence. After eight meals that paid a treat, or that used the attention head and beat persistence, the body spends credits to write that codon into the tape again, even when the codon is already there. A full tape replaces a codon the decoder was ignoring, so the new gene is expressed. Six writes per life, and at most ten predict genes are expressed. Later writes wait for many more verified meals. A second copy of a predict mode is a different operator: momentum, a variance gate, a longer trend, a cross-lag, a lag agreement, a token pair, or a fit on the change in the dataset. A third copy is a residual mixer. It runs the first operator, then a period-3 correction on what that operator missed. On the dataset, the third linear copy fits x0·x1 on the line's leftover. A further copy is a duplicate again. A child keeps the tape and starts the count over. The sidebar shows the mean number of predict genes. A gold ring on a body means the last meal paid a treat. The microscope shows the law.

The governor checkbox is an environmental controller. Every 500 ticks it reads turnover, diet share, and regime changes. A full tank with almost no births or deaths raises entropy and a capped holding tax, so a body that stops beating persistence loses its slot. A crash eases that tax and reopens feed. A crowded niche loses a little bandwidth and a quiet niche gains a little. Meals are still paid only for beating persistence. The sliders stay the baseline; the line under them shows the effective pressure. Moving a slider snaps that one channel back to your hand.

Sliders are environmental physics:

- Nutrient valves open or close a niche's bandwidth.
- Noise injection is a famine. Clarity drops, and lineages with a dormancy waterline sleep instead of paying to read noise.
- Entropy is the background cost of staying allocated.
- Mutation is the copy-error rate, including occasional block duplication and deletion.
- Zone barriers make it expensive to feed outside the water you are standing in.
- Packet sharing lets a lineage emit the operator it just used. On weather and the dataset, a reader is paid only for the leftover that operator missed, and only when the pair still beats persistence. The emitter's royalty is that same leftover, and only when the emitter's own forecast beat persistence. On language, a body that has listened can speak eight symbols, each one the letter that usually followed the last. A neighbor is paid when those words beat persistence on the next window, and the speaker's royalty is that same gain. A string that does not match the book does not mint credits. Gold lines on the canvas are speech. The words sit on the line. The fossil log records a line when it pays.
- Live blend mixes in real data. Live weather is Open-Meteo hourly temperature. Live arXiv is a rotating sample of abstracts, hashed into the token alphabet. `feeds/linear.csv` is loaded at startup and blended into the dataset niche by the same slider. Drop a replacement CSV of four numeric columns there if you want a Kaggle extract in the water.

Save writes `snapshots/tank.bin`. Restore loads that same file. The checkpoint is tied to this build.

Stash writes ten genomes to `genomes/founders.json`. A life under 600 ticks does not qualify. The score is the sustained rent rate after that, weighted by offspring, regime flips lived through, regulatory gates, and a feed that reaches arXiv or peers. The same species keeps its older life, so a young credits-per-tick peak does not stay on the list. If that body had an attention head, the line also stores those weights, and the next seed starts from them. The file is a log. The latest run is the stasis set. Next seed hatches about seven bodies from each tape: a third exact, the rest with one or two point mutations, placed in the zone their first feed gene eats. The tank still does not use this list to decide who eats during a run, and the score does not mint credits. Kernel starts from the original ancestor and leaves the file in place. `--fresh` does the same for one process. A running tank also appends the file every 10000 ticks once a genome qualifies.

## What this version leaves out

The tape is a 4-letter codon genome with six trait kinds, not an open bytecode machine. Emitted tools are the parameterized filters from the first tool stage: a template, a majority token, or a 3-weight fit, checked against the next real window. A general interpreter, with instruction limits and a shared tool registry, is the next stage, and it is not in this process.
