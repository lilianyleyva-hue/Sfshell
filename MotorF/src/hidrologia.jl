# hidrologia.jl — Motor de física F (10/12)
# Agua que corre de verdad sobre el terreno (modelo de "tuberías virtuales" de aguas someras):
# charcos, arroyos, ríos, lagos, desbordes. El agua arrastra tierra (erosión) y la deja donde
# frena (sedimentación). Las laderas empapadas o con mucha nieve se deslizan.
# Todo corre en paralelo si arrancas Julia con hilos:  julia -t auto

const G_AGUA = 9.81

function actualizar_base!(t::Terreno)
    n = t.n
    Threads.@threads for k in 1:n
        for i in 1:n
            t.base[i, k] = t.roca[i, k] + t.suelo[i, k] + t.nieve[i, k]
        end
    end
end

"""
    paso_agua!(t, dt; erosion=1.0, maxSub=6)

Avanza el agua `dt` segundos. Si el paso es demasiado grande para ser estable, el agua avanza
menos tiempo (nunca explota). `erosion` = 0 desactiva el transporte de tierra.
"""
function paso_agua!(t::Terreno, dt::Float64; erosion::Float64 = 1.0, maxSub::Int = 6)
    n = t.n; dx = t.dx
    # paso estable (CFL) según el agua de tierra firme
    dmax = 0.0; vmx = 0.0
    for k in 1:n, i in 1:n
        t.oceano[i, k] && continue
        dmax = max(dmax, t.agua[i, k])
        vmx = max(vmx, abs(t.vx[i, k]) + abs(t.vz[i, k]))
    end
    dtmax = 0.45 * dx / (sqrt(G_AGUA * max(dmax, 1e-3)) + vmx + 1e-3)
    nsub = clamp(ceil(Int, dt / dtmax), 1, maxSub)
    h = min(dt / nsub, dtmax)
    area = dx * dx
    for _ in 1:nsub
        # 1) flujos hacia los 4 vecinos (con rozamiento: láminas finas casi no corren)
        Threads.@threads for k in 1:n
            for i in 1:n
                d = t.agua[i, k]
                if t.oceano[i, k] || d <= 1e-6
                    t.fL[i, k] = 0.0; t.fR[i, k] = 0.0; t.fT[i, k] = 0.0; t.fB[i, k] = 0.0
                    continue
                end
                H0 = t.base[i, k] + d
                am = 1 / (1 + h * (0.2 + 0.01 / max(d, 0.005)))
                c = h * G_AGUA * dx
                fl = i > 1 ? max(0.0, t.fL[i, k] * am + c * (H0 - t.base[i - 1, k] - t.agua[i - 1, k])) : 0.0
                fr = i < n ? max(0.0, t.fR[i, k] * am + c * (H0 - t.base[i + 1, k] - t.agua[i + 1, k])) : 0.0
                ft = k > 1 ? max(0.0, t.fT[i, k] * am + c * (H0 - t.base[i, k - 1] - t.agua[i, k - 1])) : 0.0
                fb = k < n ? max(0.0, t.fB[i, k] * am + c * (H0 - t.base[i, k + 1] - t.agua[i, k + 1])) : 0.0
                s = fl + fr + ft + fb
                if s > 0
                    K = min(1.0, d * area / (s * h))   # no sacar más agua de la que hay
                    fl *= K; fr *= K; ft *= K; fb *= K
                end
                t.fL[i, k] = fl; t.fR[i, k] = fr; t.fT[i, k] = ft; t.fB[i, k] = fb
            end
        end
        # 2) profundidad y velocidad
        Threads.@threads for k in 1:n
            for i in 1:n
                inL = i > 1 ? t.fR[i - 1, k] : 0.0
                inR = i < n ? t.fL[i + 1, k] : 0.0
                inT = k > 1 ? t.fB[i, k - 1] : 0.0
                inB = k < n ? t.fT[i, k + 1] : 0.0
                fout = t.fL[i, k] + t.fR[i, k] + t.fT[i, k] + t.fB[i, k]
                d0 = t.agua[i, k]
                d1 = max(0.0, d0 + h * (inL + inR + inT + inB - fout) / area)
                t.tmp1[i, k] = d1
                wx = (inL - t.fL[i, k] + t.fR[i, k] - inR) * 0.5
                wz = (inT - t.fT[i, k] + t.fB[i, k] - inB) * 0.5
                dm = 0.5 * (d0 + d1)
                if dm > 1e-3
                    t.vx[i, k] = clamp(wx / (dx * dm), -10.0, 10.0)
                    t.vz[i, k] = clamp(wz / (dx * dm), -10.0, 10.0)
                else
                    t.vx[i, k] = 0.0; t.vz[i, k] = 0.0
                end
            end
        end
        copyto!(t.agua, t.tmp1)

        # 3) erosión / sedimentación
        if erosion > 0
            Threads.@threads for k in 2:(n - 1)
                for i in 2:(n - 1)
                    t.oceano[i, k] && continue
                    d = t.agua[i, k]
                    sed = t.sedimento[i, k]
                    if d < 1e-4
                        t.suelo[i, k] += sed; t.sedimento[i, k] = 0.0
                        continue
                    end
                    gx = (t.base[i + 1, k] - t.base[i - 1, k]) / (2 * dx)
                    gz = (t.base[i, k + 1] - t.base[i, k - 1]) / (2 * dx)
                    s2 = gx * gx + gz * gz
                    sinA = sqrt(s2 / (1 + s2))
                    v = sqrt(t.vx[i, k]^2 + t.vz[i, k]^2)
                    cap = 0.02 * erosion * max(sinA, 0.03) * v * clamp(d / 0.05, 0.0, 1.0)
                    if sed < cap
                        # las raíces sujetan la tierra
                        amt = min(0.4 * (cap - sed) * h, 0.02) * (1 - 0.8 * t.vegetacion[i, k])
                        s1 = min(amt, t.suelo[i, k])
                        t.suelo[i, k] -= s1
                        rr = (amt - s1) * 0.15      # la roca es mucho más dura
                        t.roca[i, k] -= rr
                        t.sedimento[i, k] = sed + s1 + rr
                    else
                        amt = min(0.6 * (sed - cap) * h, sed)
                        t.suelo[i, k] += amt
                        t.sedimento[i, k] = sed - amt
                    end
                end
            end
            # el sedimento viaja con el agua
            Threads.@threads for k in 1:n
                for i in 1:n
                    t.tmp2[i, k] = muestra(t.sedimento, n, i - t.vx[i, k] * h / dx, k - t.vz[i, k] * h / dx)
                end
            end
            copyto!(t.sedimento, t.tmp2)
            actualizar_base!(t)
        end

        # 4) mar abierto (nivel fijo, se traga el sedimento) y bocas de cueva
        for k in 1:n, i in 1:n
            if t.oceano[i, k]
                t.agua[i, k] = max(t.nivelMar - t.base[i, k], 0.0)
                t.vx[i, k] = 0.0; t.vz[i, k] = 0.0
                t.sedimento[i, k] = 0.0
            elseif t.sumidero[i, k]
                t.agua[i, k] *= exp(-h / 20)
            end
        end
    end
    return t
end

"""
    paso_deslizamientos!(t, dt)

Ladera más empinada de lo que aguanta su material → se desliza. La tierra empapada aguanta
mucho menos (deslaves después de lluvias fuertes), las raíces la sujetan, y la nieve húmeda
se viene abajo antes que la seca (aludes).
"""
function paso_deslizamientos!(t::Terreno, dt::Float64)
    n = t.n; dx = t.dx
    fill!(t.tmp1, 0.0); fill!(t.tmp2, 0.0)
    rate = min(1.0, dt / 60)
    for k in 2:(n - 1), i in 2:(n - 1)
        t.oceano[i, k] && continue
        b = t.base[i, k]
        tanS = 0.8 - 0.45 * t.humedad[i, k] + 0.25 * t.vegetacion[i, k] + 0.3 * t.dosel[i, k]   # raíces
        tanN = t.temperatura[i, k] > 0 ? 0.55 : 0.95
        su = t.suelo[i, k]; nv = t.nieve[i, k]
        for (a, c) in ((i + 1, k), (i - 1, k), (i, k + 1), (i, k - 1))
            dh = b - t.base[a, c]
            dh <= 0 && continue
            lim = tanS * dx
            if dh > lim && su > 0.01
                mv = min((dh - lim) * 0.25 * rate, su * 0.25)
                t.tmp1[i, k] -= mv; t.tmp1[a, c] += mv
            end
            limN = tanN * dx
            if dh > limN && nv > 0.01
                mv = min((dh - limN) * 0.25 * rate, nv * 0.25)
                t.tmp2[i, k] -= mv; t.tmp2[a, c] += mv
            end
        end
    end
    for k in 1:n, i in 1:n
        d = t.tmp1[i, k]
        if d != 0
            t.suelo[i, k] = max(t.suelo[i, k] + d, 0.0)
            d < -0.003 && (t.vegetacion[i, k] *= 0.97)     # el deslave arranca plantas
            d > 0.003 && (t.humedad[i, k] = max(t.humedad[i, k], 0.7))  # llega barro
        end
        t.tmp2[i, k] != 0 && (t.nieve[i, k] = max(t.nieve[i, k] + t.tmp2[i, k], 0.0))
    end
    actualizar_base!(t)
    return t
end
