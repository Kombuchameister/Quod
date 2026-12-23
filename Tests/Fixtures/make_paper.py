#!/usr/bin/env python3
"""Writes paper.pdf, a made-up paper with known right and wrong steps, and cases.json: where each step is and what the check should say.
Usage: make_paper.py <output folder>. Needs pdflatex."""
import json, os, re, subprocess, sys

OK, BAD = "holds", "wrong"
# name, expected, words before, the display
CASES = [
 ("oscillator-energy", OK, r"With the trajectory $x(t)=A\cos(\omega_0 t)$ the total energy is conserved,", r"\frac{1}{2}m\dot{x}(t)^2+\frac{1}{2}k\,x(t)^2=\frac{1}{2}kA^2 ."),
 ("period-swapped", BAD, r"The period of the free motion follows from the frequency introduced in Sec.~1,", r"T=\frac{2\pi}{\omega_0}=2\pi\sqrt{\frac{k}{m}} ."),
 ("susceptibility-modulus", OK, r"Taking the squared modulus of the response function of Sec.~1 at real frequency gives", r"|\chi(\omega)|^2=\frac{1}{m^2}\,\frac{1}{(\omega_0^2-\omega^2)^2+\gamma^2\omega^2} ."),
 ("susceptibility-imag-sign", BAD, r"Its imaginary part, which sets the absorbed power, is", r"\operatorname{Im}\chi(\omega)=-\frac{1}{m}\,\frac{\gamma\omega}{(\omega_0^2-\omega^2)^2+\gamma^2\omega^2} ."),
 ("gaussian-norm", OK, r"The packet $\psi$ defined in Sec.~2 is normalised, since", r"\int_{-\infty}^{\infty}|\psi(x)|^2\,dx=\frac{1}{\sqrt{\pi}\,\sigma}\int_{-\infty}^{\infty}e^{-x^2/\sigma^2}\,dx=1 ."),
 ("gaussian-variance", BAD, r"The mean square width of the same packet is", r"\langle x^2\rangle=\int_{-\infty}^{\infty}x^2|\psi(x)|^2\,dx=\sigma^2 ."),
 ("momentum-variance", OK, r"For the kinetic term we need", r"\langle p^2\rangle=-\hbar^2\int_{-\infty}^{\infty}\psi(x)\,\psi''(x)\,dx=\frac{\hbar^2}{2\sigma^2} ."),
 ("partition-sum", OK, r"With the levels $E_n$ of Sec.~3 the partition function sums to", r"Z=\sum_{n=0}^{\infty}e^{-\beta E_n}=\frac{1}{2\sinh(\beta\hbar\omega/2)} ."),
 ("mean-energy", OK, r"The mean energy follows by differentiation,", r"U=-\frac{\partial}{\partial\beta}\ln Z=\frac{\hbar\omega}{2}\coth\!\left(\frac{\beta\hbar\omega}{2}\right) ."),
 ("mean-energy-planck", BAD, r"which can be written with the thermal occupation as", r"\frac{\hbar\omega}{2}\coth\!\left(\frac{\beta\hbar\omega}{2}\right)=\hbar\omega\left(\frac{1}{e^{\beta\hbar\omega}-1}+1\right) ."),
 ("lorentz-invariant", OK, r"Using the boost of Sec.~4, the interval is unchanged:", r"c^2t'^2-x'^2=c^2t^2-x^2 ."),
 ("velocity-addition", BAD, r"Two successive boosts along the same axis combine to the speed", r"w=\frac{u+v}{1+uv/c^2},\qquad 1-\frac{w^2}{c^2}=\frac{(1-u^2/c^2)(1-v^2/c^2)}{1+u^2v^2/c^4} ."),
 ("gamma-expansion", OK, r"For slow motion, $v\ll c$, we expand to second order in $v/c$,", r"\gamma(v)\approx 1+\frac{v^2}{2c^2} ."),
 ("pauli-product", OK, r"The spin matrices of Sec.~5 satisfy", r"\sigma_x\sigma_y=i\sigma_z ."),
 ("pauli-commutator", BAD, r"and therefore their commutator is", r"[\sigma_y,\sigma_z]=\sigma_y\sigma_z-\sigma_z\sigma_y=i\sigma_x ."),
 ("log-derivative", OK, r"Integrating by parts, for $a>0$,", r"\int_0^\infty x^2e^{-ax}\,dx=\frac{2}{a}\int_0^\infty x\,e^{-ax}\,dx=\frac{2}{a^3} ."),
 ("quadratic-roots", OK, r"The two poles of $\chi$ lie at", r"\omega_\pm=-\frac{i\gamma}{2}\pm\sqrt{\omega_0^2-\frac{\gamma^2}{4}},\qquad \omega_+\omega_-=-\omega_0^2 ."),
 ("coulomb-laplacian", BAD, r"For the screened potential $\phi$ of Sec.~6 and $r>0$,", r"\frac{1}{r^2}\frac{d}{dr}\left(r^2\frac{d\phi}{dr}\right)=\frac{\phi(r)}{\lambda} ."),
 ("coulomb-charge", OK, r"The screening charge enclosed by a large sphere is", r"-\frac{\varepsilon_0}{\lambda^2}\int_0^\infty 4\pi r^2\phi(r)\,dr=-Q ."),
 ("sqrt-branch", BAD, r"With the detuning $\delta$ of Sec.~6 the splitting simplifies to", r"\sqrt{\delta^2}=\delta ."),
]
INTRO = r"""
\section{Driven oscillator}
We consider a particle of mass $m>0$ in a harmonic trap of stiffness $k>0$. Throughout, the natural frequency is $\omega_0=\sqrt{k/m}$, the damping rate is $\gamma>0$, and all
amplitudes $A$ are real. The linear response function of the damped oscillator is
\[\chi(\omega)=\frac{1}{m}\,\frac{1}{\omega_0^2-\omega^2-i\gamma\omega},\]
where the drive frequency $\omega$ is real.
\section{Wave packet}
The ground state is described by the real Gaussian packet
\[\psi(x)=\frac{1}{\pi^{1/4}\sqrt{\sigma}}\,e^{-x^2/(2\sigma^2)},\]
with a width $\sigma>0$. Planck's constant $\hbar$ is kept explicit.
\newpage
\section{Thermal state}
The oscillator levels are $E_n=\hbar\omega\left(n+\tfrac12\right)$ with $n=0,1,2,\dots$, and the inverse temperature is $\beta>0$. In this section $\omega>0$ is the trap frequency.
\section{Moving frame}
A boost with speed $v$, where $0<v<c$, reads
\[t'=\gamma(v)\left(t-\frac{vx}{c^2}\right),\qquad x'=\gamma(v)\,(x-vt),\qquad \gamma(v)=\frac{1}{\sqrt{1-v^2/c^2}}.\]
Here $\gamma(v)$ is the Lorentz factor and not the damping rate. A second speed $u$ obeys $0<u<c$ as well.
\section{Spin}
We use the matrices
\[\sigma_x=\begin{pmatrix}0&1\\1&0\end{pmatrix},\quad\sigma_y=\begin{pmatrix}0&-i\\i&0\end{pmatrix},\quad\sigma_z=\begin{pmatrix}1&0\\0&-1\end{pmatrix}.\]
\section{Screening}
A charge $Q$ is screened over the length $\lambda>0$, which gives the potential
\[\phi(r)=\frac{Q}{4\pi\varepsilon_0}\,\frac{e^{-r/\lambda}}{r}.\]
The detuning $\delta$ is real and may have either sign.
\newpage
\section{Results}
"""
FILLER = r"This result is used below when the measured spectra are compared with the model, and the comparison does not depend on the choice of units. "

def main(out):
    os.makedirs(out, exist_ok=True)
    body = []
    for i, (name, _, words, display) in enumerate(CASES):
        body.append(rf"{words}\mark{{{i}}}{{a}}\begin{{equation}}{display}\end{{equation}}\mark{{{i}}}{{b}}\noindent {FILLER * 3}\par")
    tex = r"""\documentclass[11pt,a4paper]{article}\usepackage{amsmath,amssymb}\usepackage[margin=3cm]{geometry}
\newwrite\marks\immediate\openout\marks=marks.txt
\renewcommand{\mark}[2]{\pdfsavepos\write\marks{#1 #2 \thepage\space\the\pdflastypos}}
\title{Response, screening and spin in a trapped system}\author{A test paper made for Quod}\date{}
\begin{document}\maketitle""" + INTRO + "\n\n".join(body) + r"\end{document}"
    open(f"{out}/paper.tex", "w").write(tex)
    for _ in range(2):
        subprocess.run(["pdflatex", "-interaction=batchmode", "paper.tex"], cwd=out, stdout=subprocess.DEVNULL, check=False)
    marks = {}
    for line in open(f"{out}/marks.txt"):
        i, end, page, y = line.split()
        marks[(int(i), end)] = (int(page), 1 - int(y) / 65536 / 72.27 * 72 / 841.89)
    cases = []
    for i, (name, expected, _, _) in enumerate(CASES):
        (page, top), (last, bottom) = marks[(i, "a")], marks[(i, "b")]
        if last != page: bottom = min(0.93, top + 0.08)
        cases.append({"name": name, "expected": expected, "page": page, "box": [0.1, round(top + 0.004, 4), 0.8, round(bottom - top - 0.004, 4)]})
    json.dump(cases, open(f"{out}/cases.json", "w"), indent=1)
    print(len(cases), "cases on pages", sorted({c["page"] for c in cases}))

main(sys.argv[1])
