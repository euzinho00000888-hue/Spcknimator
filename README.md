# Spcknimator

Animação por camadas (sem desenho) em Flutter, para Android.

## Modos
- **Quadro a quadro**: cada keyframe vale até o próximo, sem interpolação.
- **Keyframes**: o app interpola posição, escala, rotação e opacidade, com 8 curvas.

## Exportar
MP4 (modo Keyframes), spritemap Adobe, atlas (PNG + XML Sparrow + JSON),
sequência de PNGs e frame atual.

## Arquivo .spck
Guarda o projeto e as imagens num arquivo só. Salve pelo menu do projeto e abra
pelo botão de arquivo na tela inicial.

## PSD
Importa as camadas com nome, posição, opacidade, visibilidade e máscara.
Precisa ser RGB ou cinza, 8 bits. Modos de mesclagem, recortes e efeitos não são
aplicados, e pastas viram camadas soltas.

O spritemap Adobe não guarda opacidade (só esconde o que está invisível).

## FLA (Adobe Animate)
Toque no botão de abrir arquivo e escolha o `.fla` (CS5 ou mais novo). Ele vira um
projeto no modo Keyframes, com camadas, cenas, rótulos, FPS, tamanho e fundo.

- Desenhos vetoriais e símbolos viram imagens (não dá para editar o vetor).
- Classic Tween simples vira keyframes editáveis; o resto é convertido frame a frame.
- Aceleração do tween é aproximada pelas curvas do app.
- Movie clips rodam em laço.
- Não entram: Motion Tween novo (converta para frame a frame antes), Shape Tween
  (só os keyframes), máscaras do palco, câmera, sons, filtros e modos de mesclagem.

## Modern e Legacy
O editor tem dois modos. A chave **Legacy** fica em Configurações (engrenagem na tela
inicial) e no menu do projeto (ícone de ajustes no editor).

- **Legacy ligado**: editor igual ao da versão original (1.2).
- **Legacy desligado (Modern, padrão)**:
  - **Faixa de frames** com miniaturas de todos os quadros. Toque para ir, segure para o menu.
  - **Copiar e colar quadro** inteiro (todas as camadas), além de inserir, duplicar e apagar.
  - **Painel de camadas** com miniatura, mostrar/esconder, bloquear, renomear, duplicar,
    apagar e reordenar arrastando.
  - **Ferramentas com nome**: Selecionar, Mover, Escala, Girar, Pivô, Borracha e Mão.
    Uma dica no palco explica a ferramenta ativa.
  - **Pivô livre**: toque ou arraste no palco para pôr o ponto de giro onde quiser. A
    imagem não se mexe: os keyframes são compensados.
  - **Seleção**: nada vem selecionado ao importar. Toque num desenho para selecionar e
    no vazio para soltar.
  - **Mexer na tela**: dois dedos sempre fazem zoom e movem a tela (o zoom segue os dedos).
    Um dedo usa a ferramenta. Sem camada selecionada, um dedo move a tela.
  - **Marcador de coordenadas**: X, Y, giro e escala da camada, mais a posição do dedo
    com linhas-guia no palco.
  - **Borracha** com tamanho, dureza e força. Apaga só a imagem do frame atual (cria uma
    cópia editada); desfazer funciona.

## Uso rápido
1. Importe imagens (cada uma vira uma camada) ou um spritemap (PNG + JSON juntos).
2. Arraste no palco para mover. Com dois dedos: escala e giro.
3. Toque na timeline para escolher o frame; segure para o menu do frame.

## Compilar no Termux (GitHub Actions)

```bash
pkg update && pkg install git gh unzip
termux-setup-storage
gh auth login            # GitHub.com > HTTPS > login pelo navegador
gh auth setup-git

cp ~/storage/downloads/spcknimator.zip ~
cd ~ && unzip spcknimator.zip && cd spcknimator

git config --global user.name "SeuNome"
git config --global user.email "voce@exemplo.com"
git init -b main
git add .
git commit -m "Spcknimator 1.0"
gh repo create spcknimator --private --source=. --push
```

Acompanhar e baixar o APK:

```bash
gh run watch              # escolha a execução
gh run download -n spcknimator-apk -D ~/storage/downloads/spcknimator-apk
```

Se falhar:

```bash
gh run view --log-failed
```

Depois de mudar o código:

```bash
git add . && git commit -m "mudança" && git push
```

`ci/debug.keystore` é uma chave de teste (senha `android`). Ela serve para
instalar atualizações por cima. Não use para publicar na Play Store.
